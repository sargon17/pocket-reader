#!/usr/bin/env python3
"""
PocketTTS ONNX Export, Quantize & Validate — port to pocket-tts 4.0.1 / english_2026-10
=========================================================================================

Port of PocketTTS.cpp's export_onnx.py (https://github.com/VolgaGerm/PocketTTS.cpp,
commit e801e7d, MIT, (c) VolgaGerm) to pocket-tts 4.0.1 and the `english`
(= english_2026-10) model. Changes against the original:

  * pocket-tts 4.0.1 API: no `pocket_tts.conditioners`, DEFAULT_SAMPLER_DECODE_STEPS,
    the KV-cache backend has a `pad` state, Mimi `decode_from_latent` applies the
    quantizer itself, and the transformer FFN uses tanh-approximated GELU.
  * Weights: the ungated kyutai/pocket-tts-without-voice-cloning
    `languages/english/model.safetensors` (CC BY 4.0), pinned to the revision
    that pocket-tts 4.0.1 uses. Tokenizer: `languages/english/tokenizer.model`.
  * No Mimi encoder by default: the voice-cloning weights are gated. Voices are
    pre-computed FlowLM KV states. `--voice michael` converts the predefined
    voice state (`languages/english/embeddings/michael.safetensors`, already
    conditioned with BOS-before-voice) into the runtime's `.kv` file.
  * Writes `model.cfg` (temperature 0.3, no short-input padding, ...) for the runtime.
  * The Mimi decoder KV cache is 512 positions (was 250), see MIMI_CACHE_LEN.
  * flow_lm_main stays FP32: INT8 drops words. `--int8-main` still builds it for comparison.
  * Extra validation against unmodified pocket-tts: teacher-forced steps on the michael
    voice state, and whole generate_audio() runs to EOS from the written `.kv` file.

Models:
  1. mimi_encoder.onnx       — NOT exported (needs the gated voice-cloning weights).
  2. text_conditioner.onnx   — Stateless. Token IDs → text embeddings.
  3. flow_lm_main.onnx       — Stateful AR backbone with explicit KV cache.
  4. flow_lm_flow.onnx       — Stateless flow network (SimpleMLPAdaLN).
  5. mimi_decoder.onnx        — Stateful streaming decoder.

INT8 quantized (dynamic, MatMul only):
  3b. flow_lm_main_int8.onnx   (only with --int8-main)
  4b. flow_lm_flow_int8.onnx
  5b. mimi_decoder_int8.onnx

Usage:
  # Export + quantize + validate + michael voice (outputs to ./models and ./voices):
  python export_onnx.py --output-dir models --voices-dir voices --voice michael

  # Validate existing exports only:
  python export_onnx.py --output-dir models --voices-dir voices --validate-only

Requirements:
  see README.md (pocket-tts 4.0.1 breaks with tokenizers 1.x)
"""

import argparse
import copy
import logging
import math
import sys
import warnings
from pathlib import Path

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F

# Suppress noisy warnings from ONNX tracing and quantization
warnings.filterwarnings("ignore", category=DeprecationWarning, message=".*legacy.*ONNX.*")
warnings.filterwarnings("ignore", category=torch.jit.TracerWarning)
logging.getLogger("root").setLevel(logging.ERROR)

# ============================================================================
# Disable beartype BEFORE importing pocket_tts.
# pocket_tts/__init__.py calls beartype.claw.beartype_this_package() which
# auto-instruments every function/method in the package at import time.
# ONNX tracing converts Python scalars to tensors, which violates all the
# int/float type hints and causes BeartypeCallHintParamViolation errors.
# ============================================================================
import beartype
import beartype.claw
beartype.beartype = lambda func: func
beartype.claw.beartype_this_package = lambda *a, **kw: None
beartype.claw.beartype_package = lambda *a, **kw: None

from pocket_tts.models.tts_model import TTSModel
from pocket_tts.modules.stateful_module import StatefulModule, init_states, increment_steps
from pocket_tts.modules.conv import StreamingConv1d, StreamingConvTranspose1d
from pocket_tts.modules.transformer import StreamingMultiheadAttention
from pocket_tts.modules.rope import apply_rope
from pocket_tts.default_parameters import (
    DEFAULT_TEMPERATURE, DEFAULT_SAMPLER_DECODE_STEPS,
    DEFAULT_NOISE_CLAMP, DEFAULT_EOS_THRESHOLD,
)
from pocket_tts.models.model_state import _import_model_state
from pocket_tts.utils.config import CONFIGS_DIR, load_config

# Ungated Kyutai repo + the revision pocket-tts 4.0.1 pins in config/english.yaml
# (weights_path_without_voice_cloning) and utils.get_predefined_voice.
HF_REPO = "kyutai/pocket-tts-without-voice-cloning"
HF_REVISION = "a7056f505a4a8ca72d8b5fb1440071d6f1a35739"
LANGUAGE = "english"


from pocket_tts.modules.attention import _LinearKVCacheBackend
import contextlib

# Stock pocket-tts methods, saved before _monkeypatch_for_onnx() replaces them.
# validate_against_stock() restores them to compare the ONNX graphs with
# unmodified pocket-tts 4.0.1 (linear fp32 KV cache), not with the patched copy.
_STOCK = {
    (StreamingConv1d, "forward"): StreamingConv1d.forward,
    (StreamingConvTranspose1d, "forward"): StreamingConvTranspose1d.forward,
    (_LinearKVCacheBackend, "init_state"): _LinearKVCacheBackend.init_state,
    (_LinearKVCacheBackend, "append_and_get"): _LinearKVCacheBackend.append_and_get,
    (_LinearKVCacheBackend, "increment_step"): _LinearKVCacheBackend.increment_step,
}


@contextlib.contextmanager
def stock_pocket_tts():
    current = {k: getattr(*k) for k in _STOCK}
    for (cls, name), fn in _STOCK.items():
        setattr(cls, name, fn)
    try:
        yield
    finally:
        for (cls, name), fn in current.items():
            setattr(cls, name, fn)


# ============================================================================
# Constants
# ============================================================================

MAX_SEQ_LEN = 1000       # Max KV cache length for flow_lm
MIMI_CONTEXT = 250       # Mimi transformer attention context window
# Mimi KV cache allocation (circular buffer). The upstream port used 250 (= the context),
# but a call that decodes F frames writes 16*F positions first, and its earliest query
# then needs 249 older positions too: the buffer must hold context + 16*F - 1 positions,
# or the first queries of each frame lose up to 16*F-1 positions of context (measured:
# 26.6 dB SNR vs stock pocket-tts with 250, 65 dB with >= 266). 512 is exact for calls
# of up to 16 frames; the patched runtime never decodes more than 15 frames per call.
MIMI_CACHE_LEN = 512
OPSET = 17


# ============================================================================
# Helpers
# ============================================================================

def flatten_states(model: nn.Module, batch_size=1, seq_len=1000):
    """Get flat state list matching C++ StatefulRunner convention:
    sorted by module name, then sorted by key within each module."""
    states = init_states(model, batch_size=batch_size, sequence_length=seq_len)
    _sanitize_states(states)
    layout = []
    for mn in sorted(states.keys()):
        for key in sorted(states[mn].keys()):
            t = states[mn][key]
            layout.append((mn, key, list(t.shape), t.dtype))
    return layout, states


def _sanitize_states(states: dict):
    """Replace NaN with 0 in all state tensors in-place.
    Upstream init_state fills KV caches with float('nan'). The circular
    buffer returns ALL cache slots to SDPA including uninitialized ones.
    softmax(-inf) × NaN = 0 × NaN = NaN in IEEE 754, so we must zero them."""
    for mn in states:
        for key in states[mn]:
            t = states[mn][key]
            if t.is_floating_point():
                states[mn][key] = torch.where(torch.isnan(t), torch.zeros_like(t), t)


def build_model_state_dict(layout, tensors):
    """Rebuild model_state dict from flat tensor list."""
    state = {}
    for i, (mn, key, _, _) in enumerate(layout):
        state.setdefault(mn, {})[key] = tensors[i]
    return state


def extract_flat_states(layout, model_state):
    """Extract flat tensor list from model_state dict."""
    return [model_state[mn][key] for mn, key, _, _ in layout]


def export_and_report(wrapper, args, output_path, input_names, output_names,
                      dynamic_axes, *, opset=OPSET):
    """Export model and print summary."""
    with torch.no_grad():
        torch.onnx.export(
            wrapper,
            args,
            str(output_path),
            input_names=input_names,
            output_names=output_names,
            dynamic_axes=dynamic_axes,
            opset_version=opset,
            do_constant_folding=True,
            dynamo=False,  # Use legacy TorchScript exporter for compatibility
        )
    size_mb = output_path.stat().st_size / 1e6
    print(f"  ✓ {output_path.name} ({size_mb:.1f} MB)")
    return size_mb


# ============================================================================
# Model 1: Mimi Encoder (Stateless)
# ============================================================================

class MimiEncoderWrapper(nn.Module):
    """Wraps mimi encoder + speaker projection for ONNX export.

    Input:  audio [1, 1, T_samples]
    Output: conditioning [1, N_frames, 1024]

    The encoder path is fully stateless (all streaming buffers are
    initialized fresh internally via model_state=None).
    """

    def __init__(self, mimi, speaker_proj_weight):
        super().__init__()
        self.encoder = mimi.encoder
        self.encoder_transformer = mimi.encoder_transformer
        # downsample exists when encoder_frame_rate != frame_rate
        self.downsample = mimi.downsample if hasattr(mimi, 'downsample') else None
        self.speaker_proj_weight = speaker_proj_weight

    def forward(self, audio: torch.Tensor) -> torch.Tensor:
        # audio: [1, 1, T] — raw waveform at 24kHz
        # Pad to multiple of frame_size (1920 = sample_rate / frame_rate).
        # This is what upstream encode_to_latent does via pad_for_conv1d.
        # We inline it because beartype rejects tensor returns during tracing.
        # No if-branch: (frame_size - length % frame_size) % frame_size = 0 when aligned.
        frame_size = 1920  # hop_length(120) × downsample_stride(16)
        pad_amount = (frame_size - audio.shape[-1] % frame_size) % frame_size
        audio = F.pad(audio, (0, pad_amount))

        emb = self.encoder(audio, model_state=None)
        (emb,) = self.encoder_transformer(emb, model_state=None)
        if self.downsample is not None:
            emb = self.downsample(emb, model_state=None)

        # emb: [1, 512, N_frames]
        latents = emb.transpose(-1, -2).to(torch.float32)  # [1, N, 512]
        conditioning = F.linear(latents, self.speaker_proj_weight)  # [1, N, 1024]
        return conditioning


def export_mimi_encoder(model: TTSModel, output_path: Path):
    wrapper = MimiEncoderWrapper(model.mimi, model.flow_lm.speaker_proj_weight)
    wrapper.eval()
    for p in wrapper.parameters():
        p.requires_grad_(False)

    # Dummy: ~1 second of audio at 24kHz, must be multiple of frame_size=1920
    dummy_audio = torch.randn(1, 1, 23040)  # 12 frames × 1920 = 0.96s

    export_and_report(
        wrapper, (dummy_audio,), output_path,
        input_names=["audio"],
        output_names=["conditioning"],
        dynamic_axes={"audio": {2: "samples"}, "conditioning": {1: "frames"}},
    )


# ============================================================================
# Model 2: Text Conditioner (Stateless)
# ============================================================================

class TextConditionerWrapper(nn.Module):
    """Wraps LUTConditioner embedding lookup for ONNX export.

    Input:  token_ids [1, T_text] int64
    Output: embeddings [1, T_text, 1024]

    Note: upstream BaseConditioner has no output_proj — the embedding
    dimension (1024) already equals d_model, so it's just nn.Embedding.
    """

    def __init__(self, conditioner):
        super().__init__()
        self.embed = conditioner.embed  # nn.Embedding(4001, 1024)
        self.proj = conditioner.proj    # None unless the LUT is low-rank (4.x option)

    def forward(self, token_ids: torch.Tensor) -> torch.Tensor:
        x = self.embed(token_ids)
        return x if self.proj is None else self.proj(x)


def export_text_conditioner(model: TTSModel, output_path: Path):
    wrapper = TextConditionerWrapper(model.flow_lm.conditioner)
    wrapper.eval()
    for p in wrapper.parameters():
        p.requires_grad_(False)

    dummy_tokens = torch.tensor([[10, 20, 30, 40, 50]], dtype=torch.long)

    export_and_report(
        wrapper, (dummy_tokens,), output_path,
        input_names=["token_ids"],
        output_names=["embeddings"],
        dynamic_axes={"token_ids": {1: "text_len"}, "embeddings": {1: "text_len"}},
    )


# ============================================================================
# Model 3: FlowLM Main — Stateful AR Backbone
# ============================================================================

class FlowLMMainWrapper(nn.Module):
    """Wraps the FlowLM transformer backbone with explicit KV cache.

    Inputs:
      sequence       [1, S, 32]     — normalized latents (NaN = BOS)
      text_embeddings [1, T, 1024]  — conditioning (text + audio)
      state_0..11    — 6 × (cache [2,1,SEQ,16,64], step [1] int64)

    Outputs:
      conditioning   [1024]         — transformer output for flow network
      eos_logit      [1]            — raw EOS logit (thresholded in runtime)
      out_state_0..11

    Architecture:
      1. Replace NaN with bos_emb
      2. input_linear: [1, S, 32] → [1, S, 1024]
      3. Concatenate: [text_embeddings, input_] → [1, T+S, 1024]
      4. Run 6 transformer layers with KV cache
      5. out_norm → slice last S positions → take [-1] → eos linear

    State layout (18 states, 3 per layer):
      state_0:  layer 0 K cache  [1, MAX_SEQ, 16, 64] float32
      state_1:  layer 0 V cache  [1, MAX_SEQ, 16, 64] float32
      state_2:  layer 0 step     [1] int64
      state_3:  layer 1 K cache  ...
      ...
      state_15: layer 5 K cache
      state_16: layer 5 V cache
      state_17: layer 5 step
    """

    NUM_LAYERS = 6
    D_MODEL = 1024
    NUM_HEADS = 16
    DIM_PER_HEAD = 64
    ROPE_MAX_PERIOD = 10000.0

    def __init__(self, flow_lm):
        super().__init__()
        self.bos_emb = flow_lm.bos_emb           # [32]
        self.input_linear = flow_lm.input_linear  # Linear(32, 1024, bias=False)
        self.out_norm = flow_lm.out_norm          # LayerNorm(1024)
        self.out_eos = flow_lm.out_eos            # Linear(1024, 1)
        self.layers = flow_lm.transformer.layers  # 6 × StreamingTransformerLayer
        # 4.x options this wrapper does not implement: fail loudly instead of exporting a wrong graph.
        assert flow_lm.z_proj is None, "z_proj not supported"
        assert flow_lm.flow_type == "lsd", f"flow type {flow_lm.flow_type} not supported"
        for layer in self.layers:
            a = layer.self_attn
            assert a.num_kv_heads == a.num_heads and a.attn_dim == a.embed_dim, "GQA/attn_dim not supported"
            assert isinstance(layer.layer_scale_1, nn.Identity), "layer_scale not supported"

    def _attention(self, attn: StreamingMultiheadAttention, x, cache_k, cache_v, step):
        """Run one attention layer with split K/V cache state (fp16).

        Args:
            attn: The StreamingMultiheadAttention module (for weights only).
            x: Input tensor [1, L, 1024] fp32
            cache_k: K cache [1, MAX_SEQ, 16, 64] fp16
            cache_v: V cache [1, MAX_SEQ, 16, 64] fp16
            step: Current position int64 [1]

        Returns:
            output [1, L, 1024] fp32, updated_k fp16, updated_v fp16, updated_step
        """
        B, L, _ = x.shape

        # QKV projection (fp32)
        projected = attn.in_proj(x)  # [1, L, 3072]
        packed = projected.view(B, L, 3, self.NUM_HEADS, self.DIM_PER_HEAD)
        q, k, v = torch.unbind(packed, dim=2)  # each [1, L, 16, 64]

        # RoPE (expects [B, T, H, D])
        offset = step[0]  # scalar
        q, k = apply_rope(q, k, offset=offset, max_period=self.ROPE_MAX_PERIOD)

        # Cast K/V to fp16 before scatter into cache
        k_fp16 = k.half()
        v_fp16 = v.half()

        # Update KV cache (fp16) — scatter directly, no stack needed
        positions = step[0] + torch.arange(L, device=x.device, dtype=torch.long)
        idx = positions.view(1, L, 1, 1).expand(B, L, self.NUM_HEADS, self.DIM_PER_HEAD)

        updated_k = cache_k.scatter(1, idx, k_fp16)
        updated_v = cache_v.scatter(1, idx, v_fp16)

        # Slice valid region and cast to fp32 for SDPA
        valid_len = step[0] + L
        valid_k = updated_k[:, :valid_len].float()
        valid_v = updated_v[:, :valid_len].float()

        # Causal mask: [L_q, L_kv]
        q_positions = step[0] + torch.arange(L, device=x.device)
        kv_positions = torch.arange(valid_len, device=x.device)
        mask = q_positions.unsqueeze(1) >= kv_positions.unsqueeze(0)
        attn_mask = torch.log(mask.float())

        # SDPA in fp32 — ORT's CPU kernel is SIMD-optimized for fp32
        q_t = q.transpose(1, 2)
        k_t = valid_k.transpose(1, 2)
        v_t = valid_v.transpose(1, 2)
        out = F.scaled_dot_product_attention(q_t, k_t, v_t, attn_mask)

        # Reshape back
        out = out.transpose(1, 2).reshape(B, L, self.D_MODEL)
        out = attn.out_proj(out)

        new_step = step + L
        return out, updated_k, updated_v, new_step

    def forward(self, sequence, text_embeddings, *states):
        # Unpack states: k_cache, v_cache, step per layer (3 per layer)
        k_caches = [states[i * 3] for i in range(self.NUM_LAYERS)]
        v_caches = [states[i * 3 + 1] for i in range(self.NUM_LAYERS)]
        steps = [states[i * 3 + 2] for i in range(self.NUM_LAYERS)]

        # Replace NaN with BOS embedding
        sequence = torch.where(torch.isnan(sequence), self.bos_emb, sequence)
        input_ = self.input_linear(sequence)  # [1, S, 1024]

        # Prepend text conditioning
        x = torch.cat([text_embeddings, input_], dim=1)  # [1, T+S, 1024]

        out_k_caches = []
        out_v_caches = []
        out_steps = []

        for i, layer in enumerate(self.layers):
            # Self-attention (layer_scale is Identity for flow_lm)
            x_norm = layer.norm1(x)
            attn_out, new_k, new_v, new_step = self._attention(
                layer.self_attn, x_norm, k_caches[i], v_caches[i], steps[i]
            )
            x = x + attn_out

            # FFN (layer_scale is Identity). pocket-tts 4.x uses tanh-approximated GELU.
            x = layer._ff_block(x)

            out_k_caches.append(new_k)
            out_v_caches.append(new_v)
            out_steps.append(new_step)

        # Output normalization
        x = self.out_norm(x)

        conditioning = x[:, -1]
        eos_logit = self.out_eos(conditioning)

        # Pack output states: k, v, step per layer
        result = [conditioning.squeeze(0), eos_logit.squeeze(0)]
        for i in range(self.NUM_LAYERS):
            result.append(out_k_caches[i])
            result.append(out_v_caches[i])
            result.append(out_steps[i])

        return tuple(result)


def export_flow_lm_main(model: TTSModel, output_path: Path, max_seq=MAX_SEQ_LEN):
    wrapper = FlowLMMainWrapper(model.flow_lm)
    wrapper.eval()
    for p in wrapper.parameters():
        p.requires_grad_(False)

    N = FlowLMMainWrapper.NUM_LAYERS
    H = FlowLMMainWrapper.NUM_HEADS
    D = FlowLMMainWrapper.DIM_PER_HEAD

    # Dummy inputs: single AR step (seq_len=1)
    dummy_seq = torch.randn(1, 1, 32)
    dummy_text = torch.zeros(1, 0, 1024)  # empty for AR step

    # 3 states per layer: K cache (fp16), V cache (fp16), step
    dummy_states = []
    for i in range(N):
        dummy_states.append(torch.zeros(1, max_seq, H, D, dtype=torch.float16))  # K cache
        dummy_states.append(torch.zeros(1, max_seq, H, D, dtype=torch.float16))  # V cache
        dummy_states.append(torch.tensor([10], dtype=torch.long))                 # step

    args = (dummy_seq, dummy_text, *dummy_states)

    # Build input/output names
    in_names = ["sequence", "text_embeddings"]
    out_names = ["conditioning", "eos_logit"]
    dyn_axes = {
        "sequence": {1: "seq_len"},
        "text_embeddings": {1: "text_len"},
    }

    for i in range(N):
        in_names.extend([f"state_{i*3}", f"state_{i*3+1}", f"state_{i*3+2}"])
        out_names.extend([f"out_state_{i*3}", f"out_state_{i*3+1}", f"out_state_{i*3+2}"])

    export_and_report(wrapper, args, output_path, in_names, out_names, dyn_axes)


# ============================================================================
# Model 4: FlowLM Flow Network (Stateless)
# ============================================================================

class FlowLMFlowWrapper(nn.Module):
    """Wraps SimpleMLPAdaLN for ONNX export, fully flattened.

    The upstream SimpleMLPAdaLN uses TimestepEmbedder with nn.Sequential
    containing RMSNorm. The TorchScript ONNX exporter has a bug where
    register_buffer/nn.Parameter values inside nn.ModuleList items get
    dropped from the graph initializers when values are deduplicated.

    This wrapper extracts ALL parameters to the top level using
    nn.Parameter(requires_grad=False) and calls F.linear directly,
    avoiding the problematic nesting entirely.

    Inputs:
      c [?, 1024]  — conditioning from transformer
      s [?, 1]     — start time
      t [?, 1]     — target time
      x [?, 32]    — current noisy latent

    Output:
      flow_dir [?, 32]  — flow direction
    """

    def __init__(self, flow_net):
        super().__init__()
        # Time embedder 0 (processes s)
        self.te0_lin1_weight = nn.Parameter(flow_net.time_embed[0].mlp[0].weight.data, requires_grad=False)
        self.te0_lin1_bias = nn.Parameter(flow_net.time_embed[0].mlp[0].bias.data, requires_grad=False)
        self.te0_lin2_weight = nn.Parameter(flow_net.time_embed[0].mlp[2].weight.data, requires_grad=False)
        self.te0_lin2_bias = nn.Parameter(flow_net.time_embed[0].mlp[2].bias.data, requires_grad=False)
        self.te0_rms_alpha = nn.Parameter(flow_net.time_embed[0].mlp[3].alpha.data, requires_grad=False)
        self.te0_rms_eps = flow_net.time_embed[0].mlp[3].eps
        self.te0_freqs = nn.Parameter(flow_net.time_embed[0].freqs.data, requires_grad=False)

        # Time embedder 1 (processes t)
        self.te1_lin1_weight = nn.Parameter(flow_net.time_embed[1].mlp[0].weight.data, requires_grad=False)
        self.te1_lin1_bias = nn.Parameter(flow_net.time_embed[1].mlp[0].bias.data, requires_grad=False)
        self.te1_lin2_weight = nn.Parameter(flow_net.time_embed[1].mlp[2].weight.data, requires_grad=False)
        self.te1_lin2_bias = nn.Parameter(flow_net.time_embed[1].mlp[2].bias.data, requires_grad=False)
        self.te1_rms_alpha = nn.Parameter(flow_net.time_embed[1].mlp[3].alpha.data, requires_grad=False)
        self.te1_rms_eps = flow_net.time_embed[1].mlp[3].eps
        self.te1_freqs = nn.Parameter(flow_net.time_embed[1].freqs.data, requires_grad=False)

        self.cond_embed = flow_net.cond_embed
        self.input_proj = flow_net.input_proj
        self.res_blocks = nn.ModuleList(list(flow_net.res_blocks))
        self.final_layer = flow_net.final_layer

    def _timestep_embed(self, t, freqs, w1, b1, w2, b2, rms_alpha, rms_eps):
        args = t * freqs
        embedding = torch.cat([torch.cos(args), torch.sin(args)], dim=-1)
        x = F.linear(embedding, w1, b1)
        x = F.silu(x)
        x = F.linear(x, w2, b2)
        # RMSNorm (inline, no dtype casts)
        var = rms_eps + x.var(dim=-1, keepdim=True)
        x = x * (rms_alpha * torch.rsqrt(var))
        return x

    def forward(self, c, s, t, x):
        x = self.input_proj(x)
        t0 = self._timestep_embed(s, self.te0_freqs, self.te0_lin1_weight, self.te0_lin1_bias,
                                   self.te0_lin2_weight, self.te0_lin2_bias, self.te0_rms_alpha, self.te0_rms_eps)
        t1 = self._timestep_embed(t, self.te1_freqs, self.te1_lin1_weight, self.te1_lin1_bias,
                                   self.te1_lin2_weight, self.te1_lin2_bias, self.te1_rms_alpha, self.te1_rms_eps)
        t_combined = (t0 + t1) / 2.0
        c_emb = self.cond_embed(c)
        y = t_combined + c_emb
        for block in self.res_blocks:
            x = block(x, y)
        return self.final_layer(x, y)


def fix_onnx_identity_dedup(onnx_path: Path):
    """Fix TorchScript ONNX exporter bug with deduplicated initializers.

    When two nn.Parameter values have identical data (e.g. both RMSNorm.alpha
    initialized to ones), the TorchScript tracer creates Identity nodes that
    alias one to the other. But it fails to include the aliased name as an
    initializer, causing ORT to reject the graph.

    Fix: find Identity nodes whose inputs are initializers, remove them,
    and add the output names as proper initializers with copied data.
    """
    import onnx
    from onnx import numpy_helper

    model = onnx.load(str(onnx_path))

    init_map = {i.name: i for i in model.graph.initializer}
    nodes_to_remove = []
    inits_to_add = []

    for node in model.graph.node:
        if node.op_type == "Identity" and len(node.input) == 1 and len(node.output) == 1:
            src = node.input[0]
            dst = node.output[0]
            if src in init_map and dst not in init_map:
                # This is a deduplicated alias — copy the initializer data
                src_data = numpy_helper.to_array(init_map[src])
                inits_to_add.append(numpy_helper.from_array(src_data.copy(), name=dst))
                nodes_to_remove.append(node)

    if nodes_to_remove:
        for node in nodes_to_remove:
            model.graph.node.remove(node)
        for init in inits_to_add:
            model.graph.initializer.append(init)
        onnx.save(model, str(onnx_path))


def export_flow_lm_flow(model: TTSModel, output_path: Path):
    wrapper = FlowLMFlowWrapper(model.flow_lm.flow_net)
    wrapper.eval()
    for p in wrapper.parameters():
        p.requires_grad_(False)

    # Match C++ runtime shapes exactly (determined from error chain):
    # - c [1024]: rank-1, raw output from flow_lm_main conditioning
    # - s [1,1]: rank-2, runtime constructs as [batch, 1]
    # - t [1,1]: rank-2, runtime constructs as [batch, 1]
    # - x [1,32]: rank-2, runtime constructs noise as [batch, ldim]
    dummy_c = torch.randn(1024)
    dummy_s = torch.zeros(1, 1)
    dummy_t = torch.ones(1, 1)
    dummy_x = torch.randn(1, 32)

    export_and_report(
        wrapper, (dummy_c, dummy_s, dummy_t, dummy_x), output_path,
        input_names=["c", "s", "t", "x"],
        output_names=["flow_dir"],
        dynamic_axes={},  # batch dim is fixed at 1
    )

    # Fix TorchScript Identity node dedup bug
    fix_onnx_identity_dedup(output_path)


# ============================================================================
# Model 5: Mimi Decoder (Stateful Streaming)
# ============================================================================

def _monkeypatch_for_onnx():
    """Replace in-place state mutations with non-in-place equivalents.

    This must be called before tracing the mimi decoder.
    The upstream modules use in-place ops on state tensors.
    ONNX export needs functional equivalents so the tracer
    can track the data flow from input states to output states.

    Patches:
      - StreamingConv1d.forward: state["previous"][:] → state["previous"] = ...
      - StreamingConvTranspose1d.forward: layer_state[:] → state["partial"] = ...
      - _LinearKVCacheBackend.append_and_get: complete_kv uses .item() + slice
        assignment → scatter-based with tensor offset (no .item())
      - _LinearKVCacheBackend.increment_step: state["offset"] += → state["offset"] = ... +
    """
    # 4.x moved _LinearKVCacheBackend to pocket_tts.modules.attention (imported at the top)

    # --- StreamingConv1d: state["previous"][:] = ... → state["previous"] = ...
    def _conv1d_forward_onnx(self, x, model_state):
        B, C, T = x.shape
        S = self._stride
        if model_state is None:
            state = self.init_state(B, 0)
        else:
            state = self.get_state(model_state)
        TP = state["previous"].shape[-1]

        if TP and self.pad_mode == "replicate":
            assert T >= TP
            init = x[..., :1]
            new_prev = torch.where(
                state["first"].view(-1, 1, 1),
                init.expand_as(state["previous"]),
                state["previous"],
            )
            # Write back (non-in-place)
            if model_state is not None:
                self.get_state(model_state)["previous"] = new_prev
            state["previous"] = new_prev

        if TP:
            x = torch.cat([state["previous"], x], dim=-1)
        y = self.conv(x)
        if TP:
            # Non-in-place state update
            new_prev = x[..., -TP:].contiguous()
            if model_state is not None:
                self.get_state(model_state)["previous"] = new_prev
            if self.pad_mode == "replicate":
                new_first = torch.zeros_like(state["first"])
                if model_state is not None:
                    self.get_state(model_state)["first"] = new_first
        return y

    StreamingConv1d.forward = _conv1d_forward_onnx

    # --- StreamingConvTranspose1d: layer_state[:] = ... → state["partial"] = ...
    def _convtr_forward_onnx(self, x, mimi_state):
        state = self.get_state(mimi_state)
        layer_state = state["partial"]
        y = self.convtr(x)
        PT = layer_state.shape[-1]
        if PT > 0:
            # Non-in-place: add overlap to the left side
            y_start = y[..., :PT] + layer_state

            # The new partial is the rightmost PT samples (minus bias)
            new_partial = y[..., -PT:].clone()
            bias = self.convtr.bias
            if bias is not None:
                new_partial = new_partial - bias[:, None]
            self.get_state(mimi_state)["partial"] = new_partial

            # Output is everything except the trailing partial
            y = torch.cat([y_start, y[..., PT:-PT]], dim=-1)
        return y

    StreamingConvTranspose1d.forward = _convtr_forward_onnx

    # --- _LinearKVCacheBackend.init_state: split [2,B,T,H,D] → separate K,V
    # Guard against double-patching (validate_mimi_decoder calls this again)
    if not hasattr(_LinearKVCacheBackend, '_orig_init_state'):
        _LinearKVCacheBackend._orig_init_state = _LinearKVCacheBackend.init_state

        def _init_state_split_kv(self, batch_size, sequence_length, device=None, dtype=None):
            """Create split K/V caches in fp16 instead of combined [2,B,T,H,D] fp32."""
            orig = _LinearKVCacheBackend._orig_init_state(self, batch_size, sequence_length, device, dtype)
            cache = orig["cache"]
            # pocket-tts 4.x adds a "pad" state for batched generation; it is always 0
            # for batch 1, so it is dropped (the patched append_and_get ignores it).
            return {
                "cache_k": cache[0].half(),   # [B, T, H, D] fp16
                "cache_v": cache[1].half(),   # [B, T, H, D] fp16
                "offset": orig["offset"],
            }

        _LinearKVCacheBackend.init_state = _init_state_split_kv

    # --- _LinearKVCacheBackend.append_and_get: circular buffer with split K/V
    #
    # Circular buffer matching KevinAHM's approach, with split caches:
    # - Write positions wrap modularly: pos = (offset + i) % capacity
    # - Return ALL cache slots with absolute position annotations
    # - _build_attention_mask handles context windowing via pos_k

    def _append_and_get_onnx(self, k, v, state):
        if state is None:
            k_attn = k.permute(0, 2, 1, 3)
            v_attn = v.permute(0, 2, 1, 3)
            B = k_attn.shape[0]
            pos_k = torch.arange(k_attn.shape[2], device=k_attn.device, dtype=torch.long)
            pos_k = pos_k.view(1, -1).expand(B, -1)
            offset = torch.zeros(B, device=k_attn.device, dtype=torch.long)
            return k_attn, v_attn, pos_k, offset

        cache_k = state["cache_k"]  # [B, T_cap, H, D] fp16
        cache_v = state["cache_v"]  # [B, T_cap, H, D] fp16
        offset = state["offset"]    # [B] int64
        off = offset[0]             # scalar tensor (NOT .item())

        B, T_new, H, D = k.shape
        capacity = cache_k.shape[1]  # 1000

        # Cast K/V to fp16 before scatter into cache
        k_fp16 = k.half()
        v_fp16 = v.half()

        # Circular write: positions wrap modularly
        write_pos = (off + torch.arange(T_new, device=k.device, dtype=torch.long)) % capacity
        idx = write_pos.view(1, T_new, 1, 1).expand(B, T_new, H, D)

        updated_k = cache_k.scatter(1, idx, k_fp16)
        updated_v = cache_v.scatter(1, idx, v_fp16)
        state["cache_k"] = updated_k
        state["cache_v"] = updated_v

        # Build absolute position for every cache slot
        total_written = off + T_new
        all_slots = torch.arange(capacity, device=k.device, dtype=torch.long)
        last_abs = total_written - 1
        last_slot = last_abs % capacity
        delta = all_slots - last_slot
        abs_positions = torch.where(delta <= 0, last_abs + delta, last_abs + delta - capacity)
        pos_k = torch.where(abs_positions >= 0, abs_positions,
                            torch.full_like(abs_positions, -1))
        pos_k = pos_k.view(1, -1).expand(B, -1)

        # Return full cache cast back to fp32 — attention mask filters by position
        k_attn = updated_k.float().permute(0, 2, 1, 3)   # [B, H, capacity, D]
        v_attn = updated_v.float().permute(0, 2, 1, 3)
        return k_attn, v_attn, pos_k, offset

    _LinearKVCacheBackend.append_and_get = _append_and_get_onnx

    # --- _LinearKVCacheBackend.increment_step: non-in-place offset update
    def _increment_step_onnx(self, state, increment):
        state["offset"] = state["offset"] + increment

    _LinearKVCacheBackend.increment_step = _increment_step_onnx


def _restore_patches():
    """Restore original forward methods (optional cleanup)."""
    # We don't bother since this is a one-shot export script.
    pass


class MimiDecoderWrapper(nn.Module):
    """Wraps mimi decoder path with explicit states for ONNX export.

    Input:
      latent [1, N, 32]  — normalized latent from flow_lm
      state_0..state_N   — flat state tensors (all mimi states)

    Output:
      audio_frame [1, 1, T_samples]
      out_state_0..out_state_N

    The decoder path:
      1. Un-normalize: latent * emb_std + emb_mean
      2. Transpose: [1, N, 32] → [1, 32, N]
      3. Quantizer: Conv1d(32, 512, 1) → [1, 512, N]
      4. Upsample: ConvTrUpsample (stride=16) → [1, 512, N*16]
      5. Decoder transformer: 2 layers StreamingMultiheadAttention → [1, 512, N*16]
      6. SEANet decoder → [1, 1, T_samples]

    State layout: All StatefulModules in mimi are flattened (sorted by module
    name, then key). This includes encoder-side states that are pass-throughs
    in the decode path. The C++ runtime initializes all mimi states together.

    Each attention layer contributes: offset [B] int64, cache [2,B,T,H,D] float32
    Conv/ConvTranspose layers contribute: previous/first/partial buffers.
    """

    def __init__(self, model: TTSModel):
        super().__init__()
        self.emb_std = model.flow_lm.emb_std      # [32]
        self.emb_mean = model.flow_lm.emb_mean     # [32]
        self.quantizer = model.mimi.quantizer
        self.upsample = model.mimi.upsample
        self.decoder_transformer = model.mimi.decoder_transformer
        self.decoder = model.mimi.decoder

        # Compute state layout
        self.state_layout, _ = flatten_states(model.mimi, batch_size=1, seq_len=MIMI_CACHE_LEN)
        self.num_states = len(self.state_layout)

        # Identify which states are decoder-side (others are pass-through)
        self.decoder_modules = set()
        for mn, key, shape, dtype in self.state_layout:
            if mn.startswith(("decoder.", "decoder_transformer.", "upsample.")):
                self.decoder_modules.add(mn)

    def forward(self, latent, *states):
        # Build model_state dict from flat states
        model_state = build_model_state_dict(self.state_layout, states)

        # Un-normalize latent
        x = latent * self.emb_std + self.emb_mean  # [1, N, 32]
        x = x.transpose(-1, -2)                     # [1, 32, N]

        # Quantizer (DummyQuantizer: Conv1d 32→512)
        x = self.quantizer(x)                        # [1, 512, N]

        # Upsample (ConvTrUpsample1d, stride=16)
        x = self.upsample(x, model_state)            # [1, 512, N*16]

        # Decoder transformer
        (x,) = self.decoder_transformer(x, model_state)  # [1, 512, N*16]

        # SEANet decoder
        audio = self.decoder(x, model_state)          # [1, 1, T_samples]

        # Increment mimi streaming offsets
        # The upstream calls increment_steps(mimi, state, increment=16)
        # after each decode. For ONNX, we incorporate this into the model.
        # Only StreamingMultiheadAttention has increment_step.
        # Increment = number of transformer frames processed.
        # For upsample stride=16, N input frames → N*16 transformer frames.
        # But the mimi transformer uses frame_rate=12.5, so input is N frames at 12.5fps.
        # After upsample (×16), we get N*16 frames at 200fps (encoder_frame_rate).
        # The transformer processes N*16 frames, so increment = N*16.
        # But actually, the upstream does increment_steps(mimi, state, increment=16)
        # with a fixed increment of 16 per decode call. This is because each call
        # processes 1 latent frame (at 12.5fps) → 16 encoder frames.
        increment = latent.shape[1] * 16  # typically 16 for single-frame decode
        for mn in sorted(model_state.keys()):
            if "decoder_transformer" in mn and "self_attn" in mn:
                model_state[mn]["offset"] = model_state[mn]["offset"] + increment
            # StreamingConv1d doesn't have step-based increment, its state
            # is just the causal buffer which auto-updates in forward()

        # Extract updated states
        out_states = extract_flat_states(self.state_layout, model_state)

        return (audio,) + tuple(out_states)


def export_mimi_decoder(model: TTSModel, output_path: Path):

    # Apply monkeypatches for ONNX-compatible state management
    _monkeypatch_for_onnx()

    wrapper = MimiDecoderWrapper(model)
    wrapper.eval()
    for p in wrapper.parameters():
        p.requires_grad_(False)

    N = wrapper.num_states

    # Dummy: single latent frame
    dummy_latent = torch.randn(1, 1, 32)

    # Build dummy states from init_states
    _, init_state_dict = flatten_states(model.mimi, batch_size=1, seq_len=MIMI_CACHE_LEN)
    dummy_states = []
    for mn in sorted(init_state_dict.keys()):
        for key in sorted(init_state_dict[mn].keys()):
            dummy_states.append(init_state_dict[mn][key])

    args = (dummy_latent, *dummy_states)

    # Names
    in_names = ["latent"] + [f"state_{i}" for i in range(N)]
    out_names = ["audio_frame"] + [f"out_state_{i}" for i in range(N)]
    dyn_axes = {
        "latent": {1: "latent_frames"},
        "audio_frame": {2: "audio_samples"},
    }

    export_and_report(wrapper, args, output_path, in_names, out_names, dyn_axes)


# ============================================================================
# Config / Metadata Export
# ============================================================================

# ============================================================================
# INT8 Quantization
# ============================================================================

QUANT_TARGETS = ["flow_lm_flow.onnx", "mimi_decoder.onnx"]


def quantize_model(onnx_dir: Path, src_name: str, dst_name: str):
    """Apply dynamic INT8 quantization to an ONNX model."""
    from onnxruntime.quantization import quantize_dynamic, QuantType

    src_path = onnx_dir / src_name
    dst_path = onnx_dir / dst_name
    assert src_path.exists(), f"Source model not found: {src_path}"

    quantize_dynamic(
        model_input=str(src_path),
        model_output=str(dst_path),
        weight_type=QuantType.QInt8,
        op_types_to_quantize=["MatMul"],
    )

    src_mb = src_path.stat().st_size / 1e6
    dst_mb = dst_path.stat().st_size / 1e6
    print(f"  ✓ {src_name} → {dst_name} ({dst_mb:.1f} MB, {dst_mb/src_mb*100:.0f}%)")


def run_quantization(onnx_dir: Path, int8_main: bool = False):
    """Quantize the flow head and the Mimi decoder to INT8 (flow_lm_main only on request)."""
    print(f"\nINT8 Quantization")
    print("-" * 40)
    for src in QUANT_TARGETS + (["flow_lm_main.onnx"] if int8_main else []):
        dst = src.replace(".onnx", "_int8.onnx")
        quantize_model(onnx_dir, src, dst)


# ============================================================================
# Validation
# ============================================================================

def _compare(name: str, pt: np.ndarray, ox: np.ndarray, atol=1e-4, rtol=1e-4):
    """Compare PyTorch vs ONNX arrays. Returns (ok, result_string)."""
    if pt.shape != ox.shape:
        return False, f"✗ {name}: SHAPE MISMATCH pt={pt.shape} ort={ox.shape}"
    abs_diff = np.abs(pt - ox).max()
    rel_diff = abs_diff / (np.abs(pt).max() + 1e-8)
    ok = abs_diff < atol or rel_diff < rtol
    symbol = "✓" if ok else "✗"
    return ok, f"{symbol} {name} abs={abs_diff:.2e} rel={rel_diff:.2e}"


def validate_text_conditioner(model: TTSModel, onnx_dir: Path,
                               onnx_file="text_conditioner.onnx", atol=1e-4, rtol=1e-4):
    import onnxruntime as ort
    sess = ort.InferenceSession(str(onnx_dir / onnx_file))
    text = "Hello world."
    tokens = model.flow_lm.conditioner.prepare(text)  # [1, T] int64
    with torch.no_grad():
        pt_emb = model.flow_lm.conditioner(tokens)
    ort_out = sess.run(None, {"token_ids": tokens.numpy()})
    ok, msg = _compare("embeddings", pt_emb.numpy(), ort_out[0], atol=atol, rtol=rtol)
    return [(ok, f"text_conditioner: {msg}")]


def validate_mimi_encoder(model: TTSModel, onnx_dir: Path,
                           onnx_file="mimi_encoder.onnx", atol=1e-4, rtol=1e-4):
    import onnxruntime as ort
    sess = ort.InferenceSession(str(onnx_dir / onnx_file))
    audio = torch.randn(1, 1, 23040)
    frame_size = 1920
    pad_amount = (frame_size - audio.shape[-1] % frame_size) % frame_size
    audio_padded = F.pad(audio, (0, pad_amount))
    with torch.no_grad():
        pt_conditioning = model._encode_audio(audio_padded)
    ort_out = sess.run(None, {"audio": audio_padded.numpy()})
    ok, msg = _compare("conditioning", pt_conditioning.numpy(), ort_out[0], atol=atol, rtol=rtol)
    return [(ok, f"mimi_encoder: {msg}")]


def validate_flow_lm_flow(model: TTSModel, onnx_dir: Path,
                           onnx_file="flow_lm_flow.onnx", atol=1e-4, rtol=1e-4):
    import onnxruntime as ort
    sess = ort.InferenceSession(str(onnx_dir / onnx_file))
    c = torch.randn(1024)
    s = torch.zeros(1, 1)
    t = torch.ones(1, 1)
    x = torch.randn(1, 32)
    with torch.no_grad():
        pt_out = model.flow_lm.flow_net(c, s, t, x)
    ort_out = sess.run(None, {"c": c.numpy(), "s": s.numpy(), "t": t.numpy(), "x": x.numpy()})
    ok, msg = _compare("flow_dir", pt_out.reshape(-1).numpy(), ort_out[0].reshape(-1), atol=atol, rtol=rtol)
    return [(ok, f"flow_lm_flow: {msg}")]


def validate_flow_lm_main(model: TTSModel, onnx_dir: Path,
                           onnx_file="flow_lm_main.onnx", atol=1e-3, rtol=1e-3):
    import onnxruntime as ort
    max_seq = MAX_SEQ_LEN
    sess = ort.InferenceSession(str(onnx_dir / onnx_file))
    N_LAYERS = 6
    results = []

    # Text conditioning pass
    text = "Hello world."
    tokens = model.flow_lm.conditioner.prepare(text)  # [1, T] int64
    with torch.no_grad():
        text_embeddings = model.flow_lm.conditioner(tokens)
    text_len = tokens.shape[1]

    pt_state = init_states(model.flow_lm, batch_size=1, sequence_length=max_seq)
    _sanitize_states(pt_state)
    empty_seq = torch.empty(1, 0, model.flow_lm.ldim)
    with torch.no_grad():
        model._run_flow_lm_and_increment_step(
            model_state=pt_state, text_tokens=tokens, backbone_input_latents=empty_seq,
        )

    ort_k_caches = [np.zeros((1, max_seq, 16, 64), dtype=np.float16) for _ in range(N_LAYERS)]
    ort_v_caches = [np.zeros((1, max_seq, 16, 64), dtype=np.float16) for _ in range(N_LAYERS)]
    ort_steps = [np.zeros((1,), dtype=np.int64) for _ in range(N_LAYERS)]

    feed = {"sequence": np.zeros((1, 0, 32), dtype=np.float32),
            "text_embeddings": text_embeddings.numpy()}
    for i in range(N_LAYERS):
        feed[f"state_{i*3}"] = ort_k_caches[i]
        feed[f"state_{i*3+1}"] = ort_v_caches[i]
        feed[f"state_{i*3+2}"] = ort_steps[i]

    ort_out = sess.run(None, feed)
    for i in range(N_LAYERS):
        ort_k_caches[i] = ort_out[2 + i*3]
        ort_v_caches[i] = ort_out[3 + i*3]
        ort_steps[i] = ort_out[4 + i*3]

    for mn, ms in pt_state.items():
        if "layers.0.self_attn" in mn:
            pt_offset = int(ms["offset"][0].item())
            if "cache" in ms:
                pt_cache_k = ms["cache"][0, 0, :pt_offset].numpy()
            else:
                pt_cache_k = ms["cache_k"][0, :pt_offset].numpy()
            ort_step_val = int(ort_steps[0].item())
            ort_cache_k = ort_k_caches[0][0, :ort_step_val]
            # ONNX keeps K/V in fp16; 1e-3 relative is about one fp16 rounding step.
            ok, msg = _compare("kv_cache_L0_K", pt_cache_k, ort_cache_k, atol=max(atol, 1e-3), rtol=max(rtol, 1e-3))
            results.append((ok, f"flow_lm_main text: {msg}"))
            break

    # AR step
    bos_latent = torch.full((1, 1, 32), float("nan"))
    feed_ar = {"sequence": bos_latent.numpy(),
               "text_embeddings": np.zeros((1, 0, 1024), dtype=np.float32)}
    for i in range(N_LAYERS):
        feed_ar[f"state_{i*3}"] = ort_k_caches[i]
        feed_ar[f"state_{i*3+1}"] = ort_v_caches[i]
        feed_ar[f"state_{i*3+2}"] = ort_steps[i]

    ort_ar = sess.run(None, feed_ar)
    ort_ar_conditioning = ort_ar[0]
    ort_ar_eos = ort_ar[1]

    pt_state2 = init_states(model.flow_lm, batch_size=1, sequence_length=max_seq)
    _sanitize_states(pt_state2)
    with torch.no_grad():
        text_emb = model.flow_lm.conditioner(tokens)
        text_emb_cat = torch.cat([text_emb, torch.empty(1, 0, 1024)], dim=1)
        bos = torch.where(torch.isnan(bos_latent), model.flow_lm.bos_emb, bos_latent)
        input_empty = model.flow_lm.input_linear(torch.empty(1, 0, 32))

        x_text = torch.cat([text_emb_cat, input_empty], dim=1)
        for layer in model.flow_lm.transformer.layers:
            x_text = layer(x_text, pt_state2)
        increment_steps(model.flow_lm, pt_state2, increment=text_len)

        bos_input = model.flow_lm.input_linear(bos)
        x_bos = torch.cat([torch.empty(1, 0, 1024), bos_input], dim=1)
        for layer in model.flow_lm.transformer.layers:
            x_bos = layer(x_bos, pt_state2)
        increment_steps(model.flow_lm, pt_state2, increment=1)

        x_bos = model.flow_lm.out_norm(x_bos)
        pt_conditioning_raw = x_bos[:, -1].numpy()
        pt_eos_raw = model.flow_lm.out_eos(x_bos[:, -1]).numpy()

    ok1, msg1 = _compare("conditioning", pt_conditioning_raw.reshape(-1),
                    ort_ar_conditioning.reshape(-1), atol=atol, rtol=rtol)
    ok2, msg2 = _compare("eos_logit", pt_eos_raw.reshape(-1),
                    ort_ar_eos.reshape(-1), atol=atol, rtol=rtol)
    results.append((ok1, f"flow_lm_main AR: {msg1}"))
    results.append((ok2, f"flow_lm_main AR: {msg2}"))
    return results


def validate_mimi_decoder(model: TTSModel, onnx_dir: Path,
                           onnx_file="mimi_decoder.onnx", atol=1e-4, rtol=1e-4):
    import onnxruntime as ort
    sess = ort.InferenceSession(str(onnx_dir / onnx_file))
    _monkeypatch_for_onnx()
    mimi_cache_len = MIMI_CACHE_LEN
    results = []

    for mn, mod in model.mimi.named_modules():
        if isinstance(mod, StatefulModule):
            mod._module_absolute_name = mn

    pt_mimi_state = init_states(model.mimi, batch_size=1, sequence_length=mimi_cache_len)
    _sanitize_states(pt_mimi_state)

    layout = []
    for mn in sorted(pt_mimi_state.keys()):
        for key in sorted(pt_mimi_state[mn].keys()):
            t = pt_mimi_state[mn][key]
            layout.append((mn, key, list(t.shape), t.dtype))

    # Single frame test
    latent = torch.randn(1, 1, 32)
    pt_state_copy = copy.deepcopy(pt_mimi_state)
    with torch.no_grad():
        denorm = latent * model.flow_lm.emb_std + model.flow_lm.emb_mean
        # 4.x: decode_from_latent takes [B, T, C] and applies the quantizer itself
        pt_audio = model.mimi.decode_from_latent(denorm, pt_state_copy)
        increment_steps(model.mimi, pt_state_copy, increment=16)

    ort_states = extract_flat_states(layout, pt_mimi_state)
    feed = {"latent": latent.numpy()}
    for i, s in enumerate(ort_states):
        feed[f"state_{i}"] = s.numpy()
    ort_out = sess.run(None, feed)

    ok, msg = _compare("frame_0", pt_audio.numpy(), ort_out[0], atol=atol, rtol=rtol)
    results.append((ok, f"mimi_decoder: {msg}"))

    # Multi-frame streaming (4 frames)
    pt_stream_state = copy.deepcopy(pt_mimi_state)
    ort_stream_states = [s.numpy() for s in extract_flat_states(layout, pt_mimi_state)]
    for frame_idx in range(4):
        lat = torch.randn(1, 1, 32)
        with torch.no_grad():
            denorm = lat * model.flow_lm.emb_std + model.flow_lm.emb_mean
            pt_frame = model.mimi.decode_from_latent(denorm, pt_stream_state)
            increment_steps(model.mimi, pt_stream_state, increment=16)
        feed = {"latent": lat.numpy()}
        for i, s in enumerate(ort_stream_states):
            feed[f"state_{i}"] = s
        ort_frame_out = sess.run(None, feed)
        ort_stream_states = ort_frame_out[1:]
        ok, msg = _compare(f"frame_{frame_idx+1}", pt_frame.numpy(), ort_frame_out[0], atol=atol, rtol=rtol)
        results.append((ok, f"mimi_decoder: {msg}"))

    return results


def _ort_main_feed(seq, text_emb, k, v, steps):
    feed = {"sequence": seq, "text_embeddings": text_emb}
    for i in range(len(k)):
        feed[f"state_{i*3}"] = k[i]
        feed[f"state_{i*3+1}"] = v[i]
        feed[f"state_{i*3+2}"] = steps[i]
    return feed


def kv_from_voice_state(voice_state, max_seq=MAX_SEQ_LEN, n_layers=6):
    """pocket-tts voice state (per-layer cache [2,1,T,H,D] fp32 + offset) -> runtime
    layout: per layer K [1,max_seq,H,D] fp16, V [1,max_seq,H,D] fp16, step [1] int64."""
    k, v, steps = [], [], []
    for i in range(n_layers):
        st = voice_state[f"transformer.layers.{i}.self_attn"]
        off = int(st["offset"].view(-1)[0])
        if "pad" in st:
            assert int(st["pad"].view(-1)[0]) == 0, "padded voice states are not supported"
        cache = st["cache"][:, 0, :off]  # [2, off, H, D]
        assert not torch.isnan(cache).any()
        kk = np.zeros((1, max_seq) + tuple(cache.shape[2:]), dtype=np.float16)
        vv = np.zeros_like(kk)
        kk[0, :off] = cache[0].numpy().astype(np.float16)
        vv[0, :off] = cache[1].numpy().astype(np.float16)
        k.append(kk); v.append(vv); steps.append(np.array([off], dtype=np.int64))
    return k, v, steps


# Normalized latents of the last validate_voice_generation() run (real speech),
# reused by validate_mimi_against_stock().
_REAL_LATENTS: list = []


def validate_voice_generation(model: TTSModel, onnx_dir: Path, voice_file: Path,
                              main_file="flow_lm_main.onnx", flow_file="flow_lm_flow.onnx",
                              n_steps=40, atol=1e-3, rtol=1e-3):
    """End-to-end FlowLM check against stock pocket-tts 4.0.1 on the real voice state.

    PyTorch: michael voice state (fp32 linear KV cache) -> text prompt -> n_steps of
    AR generation with temp 0.3 noise. ONNX: the same voice state converted to the
    runtime's fp16 KV layout, fed the same text, the same previous latents
    (teacher forcing) and the same noise. Compares conditioning, eos_logit and the
    sampled latent at every step.
    """
    import onnxruntime as ort
    main = ort.InferenceSession(str(onnx_dir / main_file))
    flow = ort.InferenceSession(str(onnx_dir / flow_file))
    torch.manual_seed(0)
    text = "The last keeper left in 1987, when the light became automatic."
    tokens = model.flow_lm.conditioner.prepare(text)
    fl = model.flow_lm
    with stock_pocket_tts(), torch.no_grad():
        state = _import_model_state(voice_file, torch.device("cpu"))
        model._expand_kv_cache(state, sequence_length=MAX_SEQ_LEN)
        k, v, steps = kv_from_voice_state(_import_model_state(voice_file, torch.device("cpu")))
        # text prompt
        temb = fl.conditioner(tokens)
        x = fl.transformer(temb, state)
        increment_steps(fl, state, increment=tokens.shape[1])
        out = main.run(None, _ort_main_feed(np.zeros((1, 0, 32), np.float32), temb.numpy(), k, v, steps))
        k, v, steps = out[2::3], out[3::3], out[4::3]
        prev = torch.full((1, 1, fl.ldim), float("nan"))
        worst = {"conditioning": 0.0, "eos_logit": 0.0, "latent": 0.0}
        _REAL_LATENTS.clear()
        eos_pt, eos_ort = [], []
        for step in range(n_steps):
            seq = torch.where(torch.isnan(prev), fl.bos_emb, prev)
            h = fl.out_norm(fl.transformer(fl.input_linear(seq), state))[:, -1]
            increment_steps(fl, state, increment=1)
            eos = fl.out_eos(h)
            noise = torch.randn(1, fl.ldim) * (0.3 ** 0.5)
            lat = noise + fl.flow_net(h, torch.zeros(1, 1), torch.ones(1, 1), noise)  # lsd, 1 step
            o = main.run(None, _ort_main_feed(prev.numpy(), np.zeros((1, 0, 1024), np.float32), k, v, steps))
            k, v, steps = o[2::3], o[3::3], o[4::3]
            f = flow.run(None, {"c": o[0], "s": np.zeros((1, 1), np.float32),
                                "t": np.ones((1, 1), np.float32), "x": noise.numpy()})[0]
            lat_ort = noise.numpy() + f
            for name, a, b in (("conditioning", h.numpy().reshape(-1), o[0].reshape(-1)),
                               ("eos_logit", eos.numpy().reshape(-1), o[1].reshape(-1)),
                               ("latent", lat.numpy().reshape(-1), lat_ort.reshape(-1))):
                rel = np.abs(a - b).max() / (np.abs(a).max() + 1e-8)
                worst[name] = max(worst[name], rel)
            eos_pt.append(float(eos)); eos_ort.append(float(o[1].reshape(-1)[0]))
            _REAL_LATENTS.append(lat[:, None, :].clone())
            prev = lat[:, None, :]  # teacher forcing: both sides continue from the PyTorch latent
    results = []
    for name, rel in worst.items():
        ok = rel < rtol * 10  # fp16 KV cache: allow 1e-2 relative over 40 steps
        results.append((ok, f"voice e2e ({main_file}): {'✓' if ok else '✗'} {name} worst rel over {n_steps} steps={rel:.2e}"))
    same_eos = [a > DEFAULT_EOS_THRESHOLD for a in eos_pt] == [b > DEFAULT_EOS_THRESHOLD for b in eos_ort]
    results.append((same_eos, f"voice e2e ({main_file}): {'✓' if same_eos else '✗'} EOS decisions identical "
                               f"(threshold {DEFAULT_EOS_THRESHOLD}), max eos_logit pt={max(eos_pt):.2f} ort={max(eos_ort):.2f}"))
    return results


def validate_mimi_against_stock(model: TTSModel, onnx_dir: Path, onnx_file="mimi_decoder.onnx",
                                n_frames=40, rtol=1e-3, informational=False):
    """Mimi decoder ONNX (circular fp16 KV cache) vs stock 4.0.1 (linear fp32 cache).
    40 frames = 640 transformer steps, so the cache wraps. The ONNX side decodes in the
    runtime's pattern: 1 frame, then chunks of up to 15 frames."""
    import onnxruntime as ort
    sess = ort.InferenceSession(str(onnx_dir / onnx_file))
    torch.manual_seed(1)
    real = len(_REAL_LATENTS) >= n_frames
    lats = _REAL_LATENTS[:n_frames] if real else [torch.randn(1, 1, 32) for _ in range(n_frames)]
    with stock_pocket_tts(), torch.no_grad():
        st = init_states(model.mimi, batch_size=1, sequence_length=n_frames * 16)
        ref = []
        for lat in lats:
            ref.append(model.mimi.decode_from_latent(lat * model.flow_lm.emb_std + model.flow_lm.emb_mean, st))
            increment_steps(model.mimi, st, increment=16)
        ref = torch.cat(ref, dim=-1).numpy().reshape(-1)
    _monkeypatch_for_onnx()
    layout, init = flatten_states(model.mimi, batch_size=1, seq_len=MIMI_CACHE_LEN)
    states = [t.numpy() for t in extract_flat_states(layout, init)]
    got = []
    chunks, i = [], 0
    for size in [1] + [15] * n_frames:
        if i >= n_frames:
            break
        chunks.append(torch.cat(lats[i:i + size], dim=1)); i += size
    for lat in chunks:
        o = sess.run(None, {"latent": lat.numpy(), **{f"state_{i}": s for i, s in enumerate(states)}})
        got.append(o[0].reshape(-1)); states = o[1:]
    got = np.concatenate(got)
    rel = np.abs(ref - got).max() / (np.abs(ref).max() + 1e-8)
    snr = 10 * np.log10((ref ** 2).sum() / (((ref - got) ** 2).sum() + 1e-20))
    ok = rel < max(rtol, 1e-2) or informational  # INT8: reported, not judged
    kind = "real" if real else "random"
    mark = "·" if informational else "✓" if ok else "✗"
    return [(ok, f"mimi vs stock ({onnx_file}): {mark} {n_frames} {kind} latents in calls of "
                 f"{[c.shape[1] for c in chunks]} rel={rel:.2e} SNR={snr:.1f} dB")]


def read_voice_kv(path: Path, max_seq=MAX_SEQ_LEN):
    """Read a `.kv` file the way StateBufferIO::restore_from_disk does. Written apart from
    write_voice_kv() on purpose, so that it checks the file and not the writer's variables."""
    import struct
    raw = path.read_bytes()
    magic, size = struct.unpack_from("<IQ", raw, 0)
    assert magic == 0x3143564B and size == len(raw) - 12, "bad .kv header"
    current_buf, n = struct.unpack_from("<ii", raw, 12)
    assert (current_buf, n) == (0, 18)
    p, states = 20, []
    for _ in range(n):
        (ndims,) = struct.unpack_from("<i", raw, p); p += 4
        shape = struct.unpack_from(f"<{ndims}q", raw, p); p += 8 * ndims
        typ, nbytes = struct.unpack_from("<iq", raw, p); p += 12
        arr = np.frombuffer(raw, {10: "<f2", 7: "<i8"}[typ], nbytes // {10: 2, 7: 8}[typ], p).reshape(shape)
        p += nbytes
        if typ == 10:
            full = np.zeros((1, max_seq) + shape[2:], np.float16)
            full[:, :shape[1]] = arr
            arr = full
        states.append(arr)
    assert p == len(raw)
    return states[0::3], states[1::3], states[2::3]


VALIDATION_TEXTS = [
    "Hello.",
    "The last keeper left in 1987, when the light became automatic.",
    "The lighthouse stood at the edge of the village for a hundred and forty years. Nobody remembered who "
    "had built it, but everyone knew the story: a ship had been lost on the rocks, and the next spring, the "
    "families of the sailors carried the first stones up the hill. Was it true? Dr. Moore paid $4.50 to find out!",
]


def _stock_generate(model: TTSModel, voice, text: str, seed: int):
    """Unmodified generate_audio(), with the noise and latent of every generation step recorded.
    Returns (audio, chunks), chunks = one list of (noise [1,32], latent [1,32]) per text chunk."""
    fl, chunks, last_noise = model.flow_lm, [], []
    sample, normal_ = fl._sample_next_latent, torch.nn.init.normal_

    def rec_normal(t, mean=0.0, std=1.0):
        normal_(t, mean=mean, std=std)
        last_noise.append(t.clone())
        return t

    def rec_sample(sequence, text_embeddings, **kw):
        last_noise.clear()
        out = sample(sequence, text_embeddings, **kw)
        if sequence.shape[1] == 0:  # the text pass starts a chunk
            chunks.append([])
        else:
            chunks[-1].append((last_noise[0].numpy().copy(), out[0].numpy().copy()))
        return out

    torch.manual_seed(seed)
    torch.nn.init.normal_, fl._sample_next_latent = rec_normal, rec_sample
    try:
        with stock_pocket_tts(), torch.no_grad():
            audio = model.generate_audio(voice, text).numpy()
    finally:
        torch.nn.init.normal_ = normal_
        del fl._sample_next_latent
    return audio, chunks


def _latent_drift(ref, got):
    """Largest per-step relative latent difference over the steps both runs have."""
    return max(np.abs(a - b).max() / np.abs(a).max() for a, b in zip(ref, got))


def _snr(ref, got):
    return 10 * np.log10((ref ** 2).sum() / (((ref - got) ** 2).sum() + 1e-20))


def validate_full_generation(model: TTSModel, onnx_dir: Path, kv_file: Path, main_file: str, flow_file: str,
                             dec_file: str, extra_text: Path | None = None, informational=False):
    """Stock TTSModel.generate_audio() vs a Python copy of the runtime loop on the ONNX files,
    from the written `.kv` voice to EOS, with the same text chunks and the same noise.

    forced: every ONNX step gets the previous latent of the stock run. This measures the graphs
            and is the pass/fail check: same EOS step, latents within 1e-2, audio SNR > 40 dB.
    free:   ONNX continues from its own latents, like the runtime. Rounding differences grow in
            the autoregressive loop, so this is reported next to a control: the stock PyTorch
            model against itself, with only the voice state rounded to fp16.
    """
    import onnxruntime as ort
    from pocket_tts.models.text_chunking import prepare_text_prompt, split_into_best_sentences
    main, flow, dec = (ort.InferenceSession(str(onnx_dir / f)) for f in (main_file, flow_file, dec_file))
    voice = model.get_state_for_audio_prompt(kv_file.stem)
    voice16 = {m: {**st, "cache": st["cache"].half().float()} for m, st in voice.items()}
    cond = model.flow_lm.conditioner
    opts = (model.pad_with_spaces_for_short_inputs, model.remove_semicolons, model.append_terminal_punctuation,
            model.capitalize_first_letter, model.replace_characters)
    _monkeypatch_for_onnx()
    layout, init = flatten_states(model.mimi, batch_size=1, seq_len=MIMI_CACHE_LEN)
    dec_init = [t.numpy() for t in extract_flat_states(layout, init)]

    def generate_onnx(chunk, ref_steps, forced):
        prepared, guess = prepare_text_prompt(chunk, *opts)
        after_eos = guess + 2
        tokens = cond.prepare(prepared)
        max_frames = math.ceil((tokens.shape[1] / 3.0 + 2.0) * 12.5)
        with torch.no_grad():
            temb = cond(tokens).numpy()
        o = main.run(None, _ort_main_feed(np.zeros((1, 0, 32), np.float32), temb, *read_voice_kv(kv_file)))
        prev, lats, eos_step, rng = np.full((1, 1, 32), np.nan, np.float32), [], None, np.random.default_rng(0)
        for step in range(max_frames):
            o = main.run(None, _ort_main_feed(prev, np.zeros((1, 0, 1024), np.float32), o[2::3], o[3::3], o[4::3]))
            if eos_step is None and step >= 6 and o[1].item() > DEFAULT_EOS_THRESHOLD:
                eos_step = step
            if eos_step is not None and step >= eos_step + after_eos:
                break
            have_ref = step < len(ref_steps)  # a late EOS can outlast the recorded noise
            noise = ref_steps[step][0] if have_ref else \
                (rng.standard_normal((1, 32)) * model.temp ** 0.5).astype(np.float32)
            f = flow.run(None, {"c": o[0], "s": np.zeros((1, 1), np.float32),
                                "t": np.ones((1, 1), np.float32), "x": noise})[0]
            lats.append(noise + f)
            prev = (ref_steps[step][1] if forced and have_ref else lats[-1])[:, None, :]
        pcm, states, i = [], dec_init, 0
        while i < len(lats):
            a = dec.run(None, {"latent": np.stack(lats[i:i + (15 if i else 1)], axis=1),
                               **{f"state_{j}": st for j, st in enumerate(states)}})
            pcm.append(a[0].reshape(-1)); states = a[1:]; i += 15 if i else 1
        pcm = np.concatenate(pcm)
        pcm[:120] *= np.linspace(0, 1, 120, dtype=np.float32)
        # stock also runs the step on which it stops, and drops that latent
        ref_frames = len(ref_steps) - (len(ref_steps) < max_frames)
        return lats, pcm, (ref_frames, len(lats)), eos_step is not None

    results = []
    for ti, text in enumerate(VALIDATION_TEXTS + ([extra_text.read_text().strip()] if extra_text else [])):
        ref, ref_chunks = _stock_generate(model, voice, text, 100 + ti)
        chunks = split_into_best_sentences(cond.tokenizer, text, 50, opts[0], remove_semicolons=opts[1],
                                           append_terminal_punctuation=opts[2], capitalize_first_letter=opts[3],
                                           replace_characters=opts[4])
        assert len(chunks) == len(ref_chunks)
        ref_lats = [[lat for _, lat in c] for c in ref_chunks]
        for mode in ("forced", "free"):
            runs = [generate_onnx(c, r, mode == "forced") for c, r in zip(chunks, ref_chunks)]
            frames, eos = [r[2] for r in runs], all(r[3] for r in runs)
            assert sum(a for a, _ in frames) * 1920 == ref.size
            same = sum(a == b for a, b in frames)
            drift = [_latent_drift(a, r[0]) for a, r in zip(ref_lats, runs)]
            got = np.concatenate([r[1] for r in runs])
            msg = (f"{len(text)} chars, {len(chunks)} chunks: frame count equal in {same}/{len(chunks)}"
                   f" ({sum(a for a, _ in frames)} vs {sum(b for _, b in frames)} frames), EOS in {'all' if eos else 'NOT ALL'}"
                   f", latent rel worst={max(drift):.1e} median={np.median(drift):.1e}")
            if same == len(chunks):
                msg += f", audio SNR={_snr(ref, got):.1f} dB"
            if mode == "forced":
                ok = informational or (eos and same == len(chunks) and max(drift) < 1e-2 and _snr(ref, got) > 40)
            else:
                ok = eos
            mark = "✗" if not ok else "·" if informational or mode == "free" else "✓"
            results.append((ok, f"full run {ti} {mode}: {mark} {msg}"))
        if not informational:
            _, c16 = _stock_generate(model, voice16, text, 100 + ti)
            # generate_audio draws one noise stream: after a different frame count the next chunk's noise differs
            drift, same = [], 0
            for a, b in zip(ref_chunks, c16):
                if not np.array_equal(a[0][0], b[0][0]):
                    break
                drift.append(_latent_drift([x[1] for x in a], [x[1] for x in b])); same += len(a) == len(b)
            results.append((True, f"full run {ti} control: stock PyTorch vs itself, voice in fp16: frame count equal in "
                                  f"{same}/{len(drift)} comparable chunks, latent rel worst={max(drift):.1e} median={np.median(drift):.1e}"))
    return results


def run_validation(model: TTSModel, onnx_dir: Path, label: str = "FP32", voice_file: Path | None = None,
                   kv_file: Path | None = None, extra_text: Path | None = None):
    """label: FP32 (all FP32), INT8 (all INT8, the port's default) or MIXED
    (flow_lm_main FP32, flow head + Mimi decoder INT8, the recommended build).
    Returns True if all checks pass. INT8 tolerances are loose: its numbers are
    reported for comparison, the Whisper test decides about quality."""
    int8_main = label == "INT8"
    int8_rest = label in ("INT8", "MIXED")
    atol = 0.5 if int8_rest else 1e-3
    rtol = 0.1 if int8_rest else 1e-3

    print(f"\nValidation ({label})   ✓ pass  ✗ fail  · reported, only EOS is judged")
    print("-" * 40)

    all_results = []

    if label == "FP32":
        all_results.extend(validate_text_conditioner(model, onnx_dir))
        if (onnx_dir / "mimi_encoder.onnx").exists():
            all_results.extend(validate_mimi_encoder(model, onnx_dir))

    main_file = "flow_lm_main_int8.onnx" if int8_main else "flow_lm_main.onnx"
    flow_file = "flow_lm_flow_int8.onnx" if int8_rest else "flow_lm_flow.onnx"
    dec_file = "mimi_decoder_int8.onnx" if int8_rest else "mimi_decoder.onnx"
    if label != "MIXED":
        all_results.extend(validate_flow_lm_flow(model, onnx_dir, onnx_file=flow_file, atol=atol, rtol=rtol))
        all_results.extend(validate_flow_lm_main(model, onnx_dir, onnx_file=main_file, atol=atol, rtol=rtol))
        all_results.extend(validate_mimi_decoder(model, onnx_dir, onnx_file=dec_file, atol=atol, rtol=rtol))
    if voice_file is not None:
        all_results.extend(validate_voice_generation(model, onnx_dir, voice_file, main_file, flow_file,
                                                     rtol=rtol))
    all_results.extend(validate_mimi_against_stock(model, onnx_dir, dec_file, rtol=rtol,
                                                   informational=int8_rest))
    if kv_file is not None:
        all_results.extend(validate_full_generation(model, onnx_dir, kv_file, main_file, flow_file, dec_file,
                                                    extra_text, informational=int8_rest))

    all_pass = True
    for ok, msg in all_results:
        print(f"  {msg}")
        if not ok:
            all_pass = False

    if all_pass:
        print(f"  ✓ All {label} checks passed")
    else:
        print(f"  ✗ Some {label} checks failed")

    return all_pass


# ============================================================================
# Main
# ============================================================================

def write_voice_kv(voice_file: Path, out_path: Path, max_seq=MAX_SEQ_LEN):
    """Write a pocket-tts voice state as the runtime's `.kv` file (StateBufferIO::DiskSnapshot).

    File:  [u32 magic "KVC1"] [u64 blob_size] [blob]
    Blob:  [i32 current_buf=0] [i32 num_states=18], then per state, in flow_lm_main input
           order (state_0..17 = K, V, step for layers 0..5):
           [i32 ndims] [ndims x i64 shape] [i32 onnx elem type] [i64 data_bytes] [data]
    K/V are stored sliced to the used length [1, offset, 16, 64] fp16 (ONNX type 10);
    the runtime expands them to [1, max_seq, 16, 64]. step is [1] int64 (ONNX type 7).
    """
    import struct
    state = _import_model_state(voice_file, torch.device("cpu"))
    k, v, steps = kv_from_voice_state(state, max_seq)
    blob = bytearray(struct.pack("<ii", 0, 3 * len(k)))
    for kk, vv, st in zip(k, v, steps):
        off = int(st[0])
        for arr in (kk[:, :off], vv[:, :off]):
            arr = np.ascontiguousarray(arr)
            blob += struct.pack("<i", arr.ndim) + struct.pack(f"<{arr.ndim}q", *arr.shape)
            blob += struct.pack("<iq", 10, arr.nbytes) + arr.tobytes()
        blob += struct.pack("<i", 1) + struct.pack("<q", 1) + struct.pack("<iq", 7, 8) + st.tobytes()
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with open(out_path, "wb") as f:
        f.write(struct.pack("<IQ", 0x3143564B, len(blob)))
        f.write(blob)
    print(f"  ✓ {out_path} ({out_path.stat().st_size / 1e6:.1f} MB, {int(steps[0][0])} positions)")


def main():
    parser = argparse.ArgumentParser(description="PocketTTS ONNX Export (pocket-tts 4.0.1, english_2026-10)")
    parser.add_argument("--output-dir", default="./models", help="Output directory")
    parser.add_argument("--voices-dir", default="./voices", help="Where --voice writes <name>.kv")
    parser.add_argument("--voice", nargs="*", default=["michael"],
                        help="Predefined voices to convert to .kv (default: michael)")
    parser.add_argument("--export", nargs="+",
                        default=["all"],
                        choices=["all", "text", "main", "flow", "decoder"],
                        help="Which models to export (no encoder: it needs the gated weights)")
    parser.add_argument("--max-seq", type=int, default=MAX_SEQ_LEN,
                        help=f"Max KV cache length for flow_lm (default: {MAX_SEQ_LEN})")
    parser.add_argument("--int8-main", action="store_true",
                        help="Also build flow_lm_main_int8.onnx (drops words, for comparison only)")
    parser.add_argument("--validate-text", type=Path, default=None,
                        help="Text file for an extra full-generation check (default: built-in texts only)")
    parser.add_argument("--validate-only", action="store_true",
                        help="Skip export/quantize, only validate existing ONNX files")
    parser.add_argument("--no-validate", action="store_true",
                        help="Skip validation")
    args = parser.parse_args()

    output_dir = Path(args.output_dir)
    output_dir.mkdir(parents=True, exist_ok=True)

    print("=" * 60)
    print("PocketTTS ONNX Export — pocket-tts 4.0.1, english (2026-10)")
    print("=" * 60)

    from huggingface_hub import hf_hub_download

    def fetch(path: str) -> Path:
        # token=False: never send a token, so a gated file can never be fetched by accident.
        return Path(hf_hub_download(HF_REPO, path, revision=HF_REVISION, token=False))

    weights_file = fetch(f"languages/{LANGUAGE}/model.safetensors")
    tokenizer_src = fetch(f"languages/{LANGUAGE}/tokenizer.model")
    tokenizer_file = output_dir / "tokenizer.model"
    tokenizer_file.write_bytes(tokenizer_src.read_bytes())
    print(f"  ✓ weights {weights_file}")
    print(f"  ✓ {tokenizer_file}")

    config_path = CONFIGS_DIR / f"{LANGUAGE}.yaml"
    config = load_config(config_path)
    # Point straight at the ungated file: TTSModel would otherwise try the gated repo first.
    config.weights_path = str(weights_file)
    config.weights_path_without_voice_cloning = None
    temperature = config.default_temperature or DEFAULT_TEMPERATURE

    print("Loading model...")
    model = TTSModel._from_pydantic_config_with_weights(
        config,
        temp=temperature,
        sampler_decode_steps=DEFAULT_SAMPLER_DECODE_STEPS,
        noise_clamp=DEFAULT_NOISE_CLAMP,
        eos_threshold=config.default_eos_threshold,
        origin=config_path,
    )
    model.eval()

    # Runtime settings for this model (read by the patched pocket_tts.cpp, CLI flags override).
    cfg_lines = [
        f"# pocket-tts {__import__('importlib.metadata').metadata.version('pocket-tts')}, {LANGUAGE}, {HF_REPO}@{HF_REVISION}",
        f"temperature={temperature}",
        f"eos_threshold={config.default_eos_threshold}",
        f"pad_short_inputs={int(bool(config.pad_with_spaces_for_short_inputs))}",
        f"min_frames_before_eos={TTSModel._MIN_FRAMES_BEFORE_EOS}",
        f"max_chunk_tokens=50",
    ]
    (output_dir / "model.cfg").write_text("\n".join(cfg_lines) + "\n")
    print(f"  ✓ {output_dir / 'model.cfg'}: " + ", ".join(cfg_lines[1:]))
    voice_files = {}
    for name in args.voice:
        voice_files[name] = fetch(f"languages/{LANGUAGE}/embeddings/{name}.safetensors")
        write_voice_kv(voice_files[name], Path(args.voices_dir) / f"{name}.kv", args.max_seq)

    # --- Export + Quantize ---
    if not args.validate_only:
        export_all = "all" in args.export
        print(f"\nExport")
        print("-" * 40)

        if export_all or "text" in args.export:
            export_text_conditioner(model, output_dir / "text_conditioner.onnx")

        if export_all or "main" in args.export:
            export_flow_lm_main(model, output_dir / "flow_lm_main.onnx", args.max_seq)

        if export_all or "flow" in args.export:
            export_flow_lm_flow(model, output_dir / "flow_lm_flow.onnx")

        if export_all or "decoder" in args.export:
            export_mimi_decoder(model, output_dir / "mimi_decoder.onnx")

        run_quantization(output_dir, args.int8_main)

        # File listing
        print(f"\nOutput: {output_dir.absolute()}")
        total = 0
        for f in sorted(output_dir.glob("*")):
            if not f.is_file():
                continue
            size = f.stat().st_size / 1e6
            total += size
            print(f"  {f.name:30} {size:8.2f} MB")
        print(f"  {'TOTAL':30} {total:8.2f} MB")

    # --- Validate ---
    if not args.no_validate:
        voice = next(iter(voice_files.values()), None)
        kv = Path(args.voices_dir) / f"{next(iter(voice_files))}.kv" if voice_files else None
        ok = run_validation(model, output_dir, "FP32", voice, kv, args.validate_text)
        ok = run_validation(model, output_dir, "MIXED", voice, kv, args.validate_text) and ok
        if (output_dir / "flow_lm_main_int8.onnx").exists():
            ok = run_validation(model, output_dir, "INT8", voice, kv, args.validate_text) and ok
        if not ok:
            sys.exit(1)


if __name__ == "__main__":
    main()
