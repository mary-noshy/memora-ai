"""Search vectors and evidence ranking. Small CPU models, no outside API."""
import os
from pathlib import Path

import numpy as np
import onnxruntime as ort
from tokenizers import Tokenizer

MODELS = Path(os.getenv("MODELS_DIR", Path(__file__).parent / "models"))
# Provisional: from 16 questions on one made-up meeting. Re-tune on real recordings.
MIN_SCORE = float(os.getenv("MIN_EVIDENCE_SCORE", "-2.1"))


class Encoder:
    def __init__(self, name):
        self.tok = Tokenizer.from_file(str(MODELS / f"{name}.tokenizer.json"))
        self.tok.no_padding()
        self.tok.enable_truncation(512)
        o = ort.SessionOptions()
        o.intra_op_num_threads = int(os.getenv("SEARCH_THREADS", "1"))
        self.net = ort.InferenceSession(str(MODELS / f"{name}.onnx"), o, providers=["CPUExecutionProvider"])
        self.inputs = {i.name for i in self.net.get_inputs()}

    def __call__(self, *text):
        e = self.tok.encode(*text)
        f = {"input_ids": e.ids, "attention_mask": e.attention_mask, "token_type_ids": e.type_ids}
        return self.net.run(None, {k: np.array([v], np.int64) for k, v in f.items() if k in self.inputs})[0]


class Search:
    dim = 384

    def __init__(self):
        self.e5, self.ranker = Encoder("e5"), Encoder("reranker")

    def embed(self, texts, kind):
        out = []
        for t in texts:
            v = self.e5(f"{kind}: {t}")[0].mean(0)
            out.append((v / np.linalg.norm(v)).round(6).tolist())
        return out

    def rank(self, question, passages, top):
        """Best passages first. enough_evidence False means: say "not found", make no LLM call."""
        s = [float(self.ranker(question, p).ravel()[0]) for p in passages]
        order = sorted(range(len(s)), key=lambda i: -s[i])[:top]
        return {"min_score": MIN_SCORE, "enough_evidence": bool(order) and s[order[0]] >= MIN_SCORE,
                "results": [{"index": i, "score": round(s[i], 3)} for i in order]}
