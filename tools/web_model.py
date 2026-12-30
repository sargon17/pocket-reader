"""Turns the app's exported models into the files the web reader downloads.

  python tools/web_model.py <export folder> <weights from tools/voice_weights.py> <output folder>

- flow_lm_main: the app's graph takes and returns the whole 1000-position cache (24 MB) for every 80 ms of speech.
  In a browser each of those is copied in and out of WebAssembly memory. Here the cache is an input of only the
  used positions (`past_N`), and the output is only the new ones (`new_N`); JavaScript keeps the cache.
- flow_lm_main's 8-bit blocks (MatMulNBits) have no fast WebAssembly kernel in onnxruntime-web 1.31: 210 ms for
  a frame. The same weights as INT8 with one scale per channel take 29 ms, on one thread of a Ryzen 4650GE.
- text_conditioner and mimi_decoder: large FP32 weights are stored as FP16 and cast back when the model loads.
- tokenizer.json: the SentencePiece pieces and scores.
- graphics: everything for browsers with WebGPU, instead of the ONNX models (tools/web_graphics.py).
- Every file is cut into parts under Cloudflare's 25 MiB limit for one asset; manifest.json lists them.
"""
import hashlib
import json
import sys
import tempfile
from pathlib import Path

import numpy as np
import onnx
from onnx import TensorProto, helper, numpy_helper
from onnxruntime.quantization import QuantType, quantize_dynamic
from sentencepiece import sentencepiece_model_pb2

import web_graphics

PART = 20 * 1024 * 1024
LAYERS = 6


def prune(graph):
    """Removes nodes and weights that no output needs."""
    needed, kept = {o.name for o in graph.output}, []
    for node in reversed(graph.node):
        if any(o in needed for o in node.output):
            kept.append(node)
            needed.update(node.input)
    del graph.node[:]
    graph.node.extend(reversed(kept))
    weights = [i for i in graph.initializer if i.name in needed]
    del graph.initializer[:]
    graph.initializer.extend(weights)
    del graph.value_info[:]


def slim_cache(model):
    graph = model.graph
    producer = {o: n for n in graph.node for o in n.output}
    inputs, outputs = [], list(graph.output[:2])
    for layer in range(LAYERS):
        for part in range(2):
            state = f"state_{layer * 3 + part}"
            scatter = next(n for n in graph.node if n.op_type == "ScatterElements" and n.input[0] == state)
            new = producer[scatter.input[2]].input[0]  # FP32 keys or values, before the cast to FP16
            piece = next(n for n in graph.node if n.op_type == "Slice" and n.input[0] == scatter.output[0])
            cast = next(n for n in graph.node if n.op_type == "Cast" and n.input[0] == piece.output[0])
            index = layer * 2 + part
            at = list(graph.node).index(cast)
            graph.node.remove(cast)
            graph.node.insert(at, helper.make_node("Concat", [f"past_{index}", new], [cast.output[0]], axis=1))
            graph.node.append(helper.make_node("Identity", [new], [f"new_{index}"]))
            inputs.append(helper.make_tensor_value_info(f"past_{index}", TensorProto.FLOAT, [1, "past", 16, 64]))
            outputs.append(helper.make_tensor_value_info(f"new_{index}", TensorProto.FLOAT, [1, "added", 16, 64]))
    steps = {f"state_{layer * 3 + 2}" for layer in range(LAYERS)}  # always equal: one is enough
    for node in graph.node:
        for i, name in enumerate(node.input):
            if name in steps:
                node.input[i] = "step"
    kept = list(graph.input[:2]) + [helper.make_tensor_value_info("step", TensorProto.INT64, [1])] + inputs
    del graph.input[:]
    graph.input.extend(kept)
    del graph.output[:]
    graph.output.extend(outputs)
    prune(graph)
    onnx.checker.check_model(model)
    return model


def int8_per_channel(model):
    graph = model.graph
    weights = {i.name: numpy_helper.to_array(i) for i in graph.initializer}
    for node in graph.node:
        if node.op_type != "MatMulNBits":
            continue
        size = {a.name: a.i for a in node.attribute}
        assert size["bits"] == 8 and len(node.input) == 3, "expected symmetric 8-bit blocks (tools/shrink_model.py)"
        blocks = weights[node.input[1]].astype(np.float32) - 128
        scales = weights[node.input[2]].reshape(size["N"], -1, 1)
        full = (blocks * scales).reshape(size["N"], -1)[:, :size["K"]].T
        name = node.input[1] + "_fp32"
        graph.initializer.append(numpy_helper.from_array(np.ascontiguousarray(full), name))
        node.CopyFrom(helper.make_node("MatMul", [node.input[0], name], list(node.output), name=node.name))
    prune(graph)
    with tempfile.TemporaryDirectory() as folder:
        source, output = Path(folder, "fp32.onnx"), Path(folder, "int8.onnx")
        onnx.save(model, source)
        quantize_dynamic(source, output, per_channel=True, weight_type=QuantType.QInt8, op_types_to_quantize=["MatMul"],
                         extra_options={"MatMulConstBOnly": True})
        return onnx.load(output)


def store_fp16(model, smallest=100_000):
    graph = model.graph
    casts = []
    for weight in graph.initializer:
        if weight.data_type != TensorProto.FLOAT or np.prod(weight.dims) < smallest:
            continue
        name = weight.name
        weight.CopyFrom(numpy_helper.from_array(numpy_helper.to_array(weight).astype(np.float16), name + "_fp16"))
        casts.append(helper.make_node("Cast", [name + "_fp16"], [name], to=TensorProto.FLOAT))
    for i, node in enumerate(casts):
        graph.node.insert(i, node)
    return model


def embedding_fp16(model):
    """The table stays FP16 in memory too: only the rows that are looked up are cast."""
    graph = model.graph
    [gather] = graph.node
    table = graph.initializer[0]
    table.CopyFrom(numpy_helper.from_array(numpy_helper.to_array(table).astype(np.float16), table.name))
    output = gather.output[0]
    gather.output[0] = "rows_fp16"
    graph.node.append(helper.make_node("Cast", ["rows_fp16"], [output], to=TensorProto.FLOAT))
    return model


def tokenizer(path):
    proto = sentencepiece_model_pb2.ModelProto()
    proto.ParseFromString(path.read_bytes())
    assert proto.trainer_spec.model_type == 1 and proto.normalizer_spec.name == "identity", "unexpected tokenizer"
    # Scores only for normal pieces; the others are control and byte pieces.
    pieces = [[p.piece, round(p.score, 4)] if p.type == 1 else [p.piece] for p in proto.pieces]
    return json.dumps(pieces, ensure_ascii=False, separators=(",", ":")).encode()


def main():
    source, weights, output = map(Path, sys.argv[1:])
    output.mkdir(parents=True, exist_ok=True)
    for old in output.iterdir():
        if old.suffix == ".bin" or old.name == "manifest.json":
            old.unlink()
    files = {
        "text": embedding_fp16(onnx.load(source / "text_conditioner.onnx")).SerializeToString(),
        "voice": (source / "voices/michael.kv").read_bytes(),
        "tokenizer": tokenizer(source / "tokenizer.model"),
        "flow": (source / "flow_lm_flow_int8.onnx").read_bytes(),
        "decoder": store_fp16(onnx.load(source / "mimi_decoder_int8.onnx")).SerializeToString(),
        "main": int8_per_channel(slim_cache(onnx.load(source / "flow_lm_main.onnx"))).SerializeToString(),
        "graphics": web_graphics.pack(weights),
    }
    manifest = {}
    for name, data in files.items():
        parts = []
        for start in range(0, len(data), PART):
            piece = data[start:start + PART]
            # The hash in the name lets browsers and the CDN keep a part for ever.
            file = f"{name}-{hashlib.sha256(piece).hexdigest()[:16]}.bin"
            (output / file).write_bytes(piece)
            parts.append(file)
        manifest[name] = {"bytes": len(data), "parts": parts}
        print(f"{name}: {len(data) / 1e6:.1f} MB in {len(parts)}")
    (output / "manifest.json").write_text(json.dumps(manifest, indent=1))
    graphics = len(files["graphics"]) + len(files["tokenizer"])
    print(f"a browser downloads {graphics / 1e6:.0f} MB with WebGPU, {(sum(map(len, files.values())) - len(files['graphics'])) / 1e6:.0f} MB without")


main()
