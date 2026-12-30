"""Writes the weights of Pocket TTS and one voice into the file speaker/engine reads: for each tensor a line
"name size size…", then its float32 values.

  <venv of scripts/export-models.sh>/bin/python tools/voice_weights.py michael voice.bin

The tensors check.* are a short example of what goes in and out, for engines that try themselves (tools/web_graphics.py).
"""
import sys

import torch
from pocket_tts import TTSModel
from pocket_tts.modules.stateful_module import init_states

voice, output = sys.argv[1:]
model = TTSModel.load_model(language="english_2026-10")
state = model.get_state_for_audio_prompt(voice)
lm, mimi = model.flow_lm, model.mimi
out = open(output, "wb")


def put(name, tensor):
    out.write((" ".join([name, *map(str, tensor.shape)]) + "\n").encode())
    out.write(tensor.detach().float().contiguous().numpy().tobytes())


def linear(name, layer):
    put(name, layer.weight)
    if layer.bias is not None:
        put(name + ".bias", layer.bias)


def transformer(name, layers):
    for i, layer in enumerate(layers):
        for part in ("norm1", "norm2", "linear1", "linear2"):
            linear(f"{name}.{i}.{part}", getattr(layer, part))
        linear(f"{name}.{i}.in", layer.self_attn.in_proj)
        linear(f"{name}.{i}.out", layer.self_attn.out_proj)
        for part in ("layer_scale_1", "layer_scale_2"):
            if hasattr(getattr(layer, part), "scale"):
                put(f"{name}.{i}.{part}", getattr(layer, part).scale)


with torch.inference_mode():
    ids = torch.arange(lm.conditioner.embed.num_embeddings)[None]
    put("text", lm.conditioner(ids)[0])
    put("bos", lm.bos_emb)
    linear("input", lm.input_linear)
    transformer("lm", lm.transformer.layers)
    linear("norm", lm.out_norm)
    linear("eos", lm.out_eos)
    net = lm.flow_net
    zero, one = torch.zeros(1, 1), torch.ones(1, 1)
    put("flow.time", (net.time_embed[0](zero) + net.time_embed[1](one))[0] / 2)  # one step, from 0 to 1
    linear("flow.cond", net.cond_embed)
    linear("flow.input", net.input_proj)
    for i, block in enumerate(net.res_blocks):
        linear(f"flow.{i}.norm", block.in_ln)
        linear(f"flow.{i}.a", block.mlp[0])
        linear(f"flow.{i}.b", block.mlp[2])
        linear(f"flow.{i}.ada", block.adaLN_modulation[1])
    linear("flow.final.ada", net.final_layer.adaLN_modulation[1])
    linear("flow.final", net.final_layer.linear)
    put("mean", lm.emb_mean)
    put("std", lm.emb_std)
    put("up0", mimi.quantizer.output_proj.weight[:, :, 0])
    put("up", mimi.upsample.convtr.convtr.weight[:, 0])
    transformer("mimi", mimi.decoder_transformer.transformer.layers)
    for i, layer in enumerate(mimi.decoder.model):
        if hasattr(layer, "convtr"):
            linear(f"sea.{i}", layer.convtr)
        elif hasattr(layer, "conv"):
            linear(f"sea.{i}", layer.conv)
        elif hasattr(layer, "block"):
            linear(f"sea.{i}.a", layer.block[1].conv)
            linear(f"sea.{i}.b", layer.block[3].conv)
    for i, layer in enumerate([part for part in state.values() if "cache" in part]):
        length = int(layer["offset"].view(-1)[0])
        put(f"voice.{i}.k", layer["cache"][0, 0, :length])
        put(f"voice.{i}.v", layer["cache"][1, 0, :length])

    # What the flow gives for the first frame, and the sound of some frames.
    torch.manual_seed(1)
    tokens = lm.conditioner.prepare("The harbour was quiet.")
    model._expand_kv_cache(state, sequence_length=145 + tokens.shape[1] + 20)
    hidden, frames = [], [torch.full((1, 1, 32), float("nan"))]
    keep = lm.out_norm.register_forward_hook(lambda module, x, y: hidden.append(y[0, -1].clone()))
    model._run_flow_lm_and_increment_step(model_state=state, text_tokens=tokens)
    hidden.clear()
    for _ in range(20):
        frames.append(model._run_flow_lm_and_increment_step(model_state=state, backbone_input_latents=frames[-1])[0])
    keep.remove()
    frames = torch.cat(frames[1:], 1)
    put("check.tokens", tokens[0])
    put("check.direction", net(hidden[0][None], zero, one, torch.zeros(1, 32))[0])
    put("check.frames", frames[0])
    put("check.sound", mimi.decode_from_latent(frames * lm.emb_std + lm.emb_mean, init_states(mimi, batch_size=1, sequence_length=20 * 16))[0, 0])
