#!/usr/bin/env python3
# router_model.py: exports intfloat/multilingual-e5-small (MIT, 118M, 100+ languages)
# as an INT8 dynamic-quantized ONNX text encoder with Mean Pooling + L2 norm baked
# into the graph, alongside its Unigram SentencePiece vocab TSV, into
# ~/Library/Caches/Motolii/models/ (outside the repository, matching likeness_models.py).
#
# Run once in a Python environment with torch, transformers, onnx, onnxruntime:
#   python3 engine/deps/router_model.py
import json
import pathlib

import numpy as np
import onnxruntime as ort
from onnxruntime.quantization import QuantType, quantize_dynamic
import torch
import torch.nn.functional as F
from transformers import AutoModel, AutoTokenizer

MODEL_ID = "intfloat/multilingual-e5-small"
OUT_DIR = pathlib.Path.home() / "Library/Caches/Motolii/models"
OUT_DIR.mkdir(parents=True, exist_ok=True)

FP32_ONNX = OUT_DIR / "multilingual_e5_small_fp32.onnx"
INT8_ONNX = OUT_DIR / "multilingual_e5_small_int8.onnx"
VOCAB_TSV = OUT_DIR / "multilingual_e5_small_vocab.tsv"


class E5Encoder(torch.nn.Module):
    def __init__(self, base: torch.nn.Module):
        super().__init__()
        self.base = base

    def forward(self, input_ids: torch.Tensor, attention_mask: torch.Tensor) -> torch.Tensor:
        out = self.base(input_ids=input_ids, attention_mask=attention_mask).last_hidden_state
        mask = attention_mask.unsqueeze(-1).to(out.dtype)
        pooled = (out * mask).sum(dim=1) / mask.sum(dim=1).clamp(min=1e-9)
        return F.normalize(pooled, p=2, dim=-1)


def export_vocab_tsv(tok, dst: pathlib.Path) -> None:
    # Extract exact Unigram SentencePiece (piece, score) table from Hugging Face fast tokenizer JSON.
    raw = json.loads(tok.backend_tokenizer.to_str())
    vocab = raw["model"]["vocab"]
    with dst.open("w", encoding="utf-8") as f:
        for piece, score in vocab:
            safe = piece.replace("\t", " ").replace("\n", " ").replace("\r", " ")
            f.write(f"{safe}\t{score:.8f}\n")
    print(f"Wrote {len(vocab)} vocab entries -> {dst} ({dst.stat().st_size / 1e6:.1f} MB)")


def main() -> None:
    print(f"Loading {MODEL_ID} ...")
    tok = AutoTokenizer.from_pretrained(MODEL_ID)
    base = AutoModel.from_pretrained(MODEL_ID).float().eval()
    enc = E5Encoder(base).eval()

    export_vocab_tsv(tok, VOCAB_TSV)

    sample_texts = [
        "query: ホログラムと粒子が音楽の低音で暴れるタイトル用Vismパックを作って",
        "passage: apply existing shelf effects bloom glitch hologram foil swirling particles",
    ]
    batch = tok(sample_texts, padding=True, truncation=True, max_length=128, return_tensors="pt")

    print(f"Exporting FP32 ONNX -> {FP32_ONNX} ...")
    torch.onnx.export(
        enc,
        (batch["input_ids"], batch["attention_mask"]),
        str(FP32_ONNX),
        input_names=["input_ids", "attention_mask"],
        output_names=["embedding"],
        dynamic_axes={
            "input_ids": {0: "batch", 1: "seq"},
            "attention_mask": {0: "batch", 1: "seq"},
            "embedding": {0: "batch"},
        },
        opset_version=17,
        dynamo=False,
    )

    print(f"Quantizing to INT8 ONNX -> {INT8_ONNX} ...")
    quantize_dynamic(
        model_input=str(FP32_ONNX),
        model_output=str(INT8_ONNX),
        weight_type=QuantType.QUInt8,
        op_types_to_quantize=["MatMul", "Gemm"],
    )
    FP32_ONNX.unlink(missing_ok=True)
    # Remove any external data leftovers if created
    for leftover in OUT_DIR.glob("multilingual_e5_small_fp32.onnx*"):
        leftover.unlink(missing_ok=True)

    # Parity check: PyTorch FP32 vs INT8 ONNX
    with torch.no_grad():
        ref = enc(batch["input_ids"], batch["attention_mask"]).numpy()
    sess = ort.InferenceSession(str(INT8_ONNX), providers=["CPUExecutionProvider"])
    got = sess.run(
        None,
        {
            "input_ids": batch["input_ids"].numpy().astype(np.int64),
            "attention_mask": batch["attention_mask"].numpy().astype(np.int64),
        },
    )[0]
    cos = float(np.mean(np.sum(ref * got, axis=1)))
    print(
        f"Done: {INT8_ONNX} ({INT8_ONNX.stat().st_size / 1e6:.1f} MB), "
        f"shape={got.shape}, cosine_parity={cos:.5f}"
    )


if __name__ == "__main__":
    main()
