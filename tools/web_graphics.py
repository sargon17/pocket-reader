"""The weights of the model and one voice for a browser with WebGPU, in the order the shaders of js/graphics.js read them.

One file: the length of the index (4 bytes), the index as JSON (name: [start, bytes]), and the data. A layer lies in panels
of 8 outputs, and in a panel the 8 weights of each input follow each other.
- Language model and flow: INT8 with one scale for each output, as in tools/web_model.py.
- Decoder: FP16, the precision it runs in. Scales and means are multiplied into the weights here.
- check.*: a short example from Kyutai's own code. The page tries it before it trusts a graphics chip.
"""
import json

import numpy as np


def read(path):
    """The file tools/voice_weights.py writes."""
    tensors = {}
    with open(path, "rb") as file:
        while line := file.readline():
            name, *size = line.decode().split()
            size = list(map(int, size))
            tensors[name] = np.frombuffer(file.read(4 * int(np.prod(size))), "<f4").reshape(size)
    return tensors


def panels(weights):
    padded = np.pad(weights, ((0, -len(weights) % 8), (0, 0)))
    return padded.reshape(-1, 8, weights.shape[1]).transpose(0, 2, 1)


def pack(path):
    t = read(path)
    assert len(t["voice.0.k"]) == 145, "VOICE in graphics.js has the length of the voice"
    data, index, size = [], {}, 0

    def put(name, array):
        nonlocal size
        piece = array.tobytes()
        piece += bytes(-len(piece) % 16)
        index[name] = [size, len(piece)]
        data.append(piece)
        size += len(piece)

    def facts(name, scale, bias):
        rows = [np.pad(v, (0, -len(v) % 8)).reshape(-1, 1, 8) for v in (scale, bias)]
        put(name + ".facts", np.concatenate(rows, 1).astype("<f4"))

    def eight_bits(name, weights, bias=None):
        top = np.abs(weights).max(1)
        put(name, np.rint(panels(weights / top[:, None] * 127)).astype("i1"))
        facts(name, top, np.zeros(len(weights)) if bias is None else bias)

    def half(name, weights, bias=None):
        put(name, panels(weights).astype("<f2"))
        facts(name, np.ones(len(weights)), np.zeros(len(weights)) if bias is None else bias)

    def sound_layer(name, weights, bias):  # the bias is the first input
        put(name, np.concatenate([np.pad(bias, (0, -len(bias) % 8)).reshape(-1, 1, 8), panels(weights)], 1).astype("<f2"))

    def norm(name, kind="<f4"):
        put(name, np.stack([t[name], t[name + ".bias"]]).astype(kind))

    put("text", t["text"].astype("<f2"))
    put("bos", t["bos"])
    half("input", t["input"])
    for i in range(6):
        for part in ("in", "out", "linear1", "linear2"):
            eight_bits(f"lm.{i}.{part}", t[f"lm.{i}.{part}"])
        norm(f"lm.{i}.norm1"), norm(f"lm.{i}.norm2")
        put(f"voice.{i}", np.concatenate([t[f"voice.{i}.k"], t[f"voice.{i}.v"]], 2).transpose(1, 0, 2).astype("<f2"))
    norm("norm")
    half("eos", t["eos"], t["eos.bias"])
    half("flow.input", t["flow.input"], t["flow.input.bias"])
    eight_bits("flow.cond", t["flow.cond"], t["flow.cond.bias"] + t["flow.time"])
    moves = [f"flow.{i}.ada" for i in range(6)] + ["flow.final.ada"]  # all have the same input: one product
    eight_bits("flow.ada", np.concatenate([t[m] for m in moves]), np.concatenate([t[m + ".bias"] for m in moves]))
    for i in range(6):
        norm(f"flow.{i}.norm")
        for part in ("a", "b"):
            eight_bits(f"flow.{i}.{part}", t[f"flow.{i}.{part}"], t[f"flow.{i}.{part}.bias"])
    eight_bits("flow.final", t["flow.final"], t["flow.final.bias"])

    sound_layer("open", t["up0"] * t["std"], t["up0"] @ t["mean"])
    put("up", t["up"].T.astype("<f2"))
    for i in range(2):
        name = f"mimi.{i}"
        norm(name + ".norm1", "<f2"), norm(name + ".norm2", "<f2")
        for part, scale in (("in", None), ("out", "layer_scale_1"), ("linear1", None), ("linear2", "layer_scale_2")):
            weights = t[f"{name}.{part}"] * (t[f"{name}.{scale}"][:, None] if scale else 1)
            sound_layer(f"{name}.{part}", weights, np.zeros(len(weights)))

    def conv(name):
        weights = t[name].transpose(0, 2, 1)
        sound_layer(name, weights.reshape(len(weights), -1), t[name + ".bias"])

    def widen(name):  # each input step reaches over the output of two: first come the weights for the step before
        weights = t[name]
        inputs, outputs, reach = weights.shape
        ratio = reach // 2
        now, before = (weights[:, :, at:at + ratio].transpose(2, 1, 0).reshape(ratio * outputs, inputs) for at in (0, ratio))
        sound_layer(name, np.concatenate([before, now], 1), np.tile(t[name + ".bias"], ratio))

    conv("sea.0")
    for i in (2, 5, 8):
        widen(f"sea.{i}"), conv(f"sea.{i + 1}.a"), conv(f"sea.{i + 1}.b")
    conv("sea.11")
    for name in ("check.tokens", "check.direction", "check.frames", "check.sound"):
        put(name, t[name])

    head = json.dumps(index).encode()
    head += b" " * (-(len(head) + 4) % 16)
    return b"".join([len(head).to_bytes(4, "little"), head, *data])
