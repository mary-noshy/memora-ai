"""Fetch the models into MODELS_DIR (about 1.7 GB). Finished files are skipped."""
import os
import platform
import urllib.request
from pathlib import Path

OUT = Path(os.getenv("MODELS_DIR", Path(__file__).parent / "models"))
HF, GH = "https://huggingface.co", "https://github.com/k2-fsa/sherpa-onnx/releases/download"
ARM = platform.machine().lower() in ("aarch64", "arm64")
E5, RR = f"{HF}/Xenova/multilingual-e5-small/resolve/main", f"{HF}/cross-encoder/mmarco-mMiniLMv2-L12-H384-v1/resolve/main"
FILES = {
    "asr.gguf": f"{HF}/handy-computer/cohere-transcribe-2.0-gguf/resolve/main/cohere-transcribe-2.0-Q4_K_M.gguf",
    "titanet-small.onnx": f"{GH}/speaker-recongition-models/nemo_en_titanet_small.onnx",  # their spelling
    "silero_vad.onnx": f"{GH}/asr-models/silero_vad.onnx",
    "e5.onnx": f"{E5}/onnx/model_quantized.onnx", "e5.tokenizer.json": f"{E5}/tokenizer.json",
    "reranker.onnx": f"{RR}/onnx/model_{'qint8_arm64' if ARM else 'quint8_avx2'}.onnx",
    "reranker.tokenizer.json": f"{RR}/tokenizer.json",
}
if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    for name, url in FILES.items():
        if not (OUT / name).exists():
            print("downloading", name, flush=True)
            urllib.request.urlretrieve(url, OUT / f"{name}.part")
            (OUT / f"{name}.part").rename(OUT / name)
    print("models ready")
