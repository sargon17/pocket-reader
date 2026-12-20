"""Stores the weights of flow_lm_main.onnx in 8 bits, in blocks of 32: 85 MB instead of 302 MB.

  python tools/shrink_model.py <flow_lm_main FP32 .onnx> <output.onnx>

scripts/export-models.sh runs it (its venv has onnxruntime 1.32.0 and onnx 1.24.0). The output is the same file
the iPhone app ships, byte for byte.

Plain INT8 (one scale per tensor) dropped words, so the app kept FP32 until 2026-12. With one scale for every 32
weights (MatMulNBits, symmetric, accuracy level 4) the words stay. Measured on an M3 Pro with the app's engine
(ONNX Runtime 1.23.2): see the pull request that made this the default.
"""
import sys

import onnx
from onnxruntime.quantization.matmul_nbits_quantizer import MatMulNBitsQuantizer

source, output = sys.argv[1:]
quantizer = MatMulNBitsQuantizer(onnx.load(source), bits=8, block_size=32, is_symmetric=True, accuracy_level=4)
quantizer.process()
quantizer.model.save_model_to_file(output)
