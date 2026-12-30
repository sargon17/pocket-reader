"""Compares speaker/engine with Kyutai's own code on one sentence: the same tokens and frames in, the same numbers out.

  <venv of scripts/export-models.sh>/bin/python tools/check_engine.py <engine> <voice.bin> michael
"""
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np
import torch
from pocket_tts import TTSModel
from pocket_tts.modules.stateful_module import increment_steps, init_states

engine, weights, voice = sys.argv[1:]
torch.manual_seed(1)
model = TTSModel.load_model(language="english_2026-10")
state = model.get_state_for_audio_prompt(voice)
lm, mimi = model.flow_lm, model.mimi
tokens = lm.conditioner.prepare("Verification is the single biggest contributor to the code review bottleneck, and this is the conclusion our team reached.")
frames, hidden, flows = [], [], []
keep = lm.out_norm.register_forward_hook(lambda module, x, y: hidden.append(y[0, -1].clone()))
with torch.inference_mode():
    state = {name: {key: value.clone() for key, value in part.items()} for name, part in state.items()}
    model._expand_kv_cache(state, sequence_length=145 + tokens.shape[1] + 200)
    model._run_flow_lm_and_increment_step(model_state=state, text_tokens=tokens)
    hidden.clear()
    frame = torch.full((1, 1, 32), float("nan"))
    for _ in range(90):
        frame, _ = model._run_flow_lm_and_increment_step(model_state=state, backbone_input_latents=frame)
        frames.append(frame[0, 0])
        flows.append(lm.flow_net(hidden[-1][None], torch.zeros(1, 1), torch.ones(1, 1), torch.zeros(1, 32))[0])
    frames = torch.stack(frames)
    sound = mimi.decode_from_latent((frames * lm.emb_std + lm.emb_mean)[None], init_states(mimi, batch_size=1, sequence_length=90 * 16))[0, 0].numpy()
sound[:120] *= np.linspace(0, 1, 120)


def ratio(name, want, got):
    print(f"{name}: signal to error {10 * np.log10((want ** 2).sum() / ((want - got) ** 2).sum()):.1f} dB")


with tempfile.TemporaryDirectory() as folder:
    path = Path(folder)
    frames.numpy().astype("f4").tofile(path / "frames")
    subprocess.run([engine, weights, "0", "check", ",".join(map(str, tokens[0].tolist())), path / "frames", path / "states", path / "sound"], check=True)
    out = np.fromfile(path / "states", "f4").reshape(90, 1056)
    ratio("language model, 8-bit weights", torch.stack(hidden).numpy(), out[:, :1024])
    ratio("flow, 8-bit weights", torch.stack(flows).numpy(), out[:, 1024:])
    ratio("decoder, 8-bit attention", sound, np.fromfile(path / "sound", "f4"))
