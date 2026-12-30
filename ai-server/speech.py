"""Audio file -> transcript lines with times and speakers. Runs on the CPU, no outside API."""
import os
import re
from pathlib import Path

import av
import numpy as np
import sherpa_onnx
import transcribe_cpp

import clustering as cl

SR = cl.SR
MODELS = Path(os.getenv("MODELS_DIR", Path(__file__).parent / "models"))
THREADS = int(os.getenv("THREADS", os.cpu_count() or 2))
CHUNK_S = 25
PAUSE_S = 1.5
LINE_S = 15  # short lines, so tapping a source lands on the right words


def decode(path):
    """Any audio or video file as 16 kHz mono float32."""
    out = []
    with av.open(str(path)) as f:
        if not f.streams.audio:
            raise ValueError("The file has no audio.")
        rs = av.AudioResampler(format="flt", layout="mono", rate=SR)
        for frame in f.decode(audio=0):
            out += [x.to_ndarray().ravel() for x in rs.resample(frame)]
        out += [x.to_ndarray().ravel() for x in rs.resample(None)]
    return np.concatenate(out).astype(np.float32) if out else np.zeros(0, np.float32)


def trim_loop(words, max_n=8, repeats=3):
    """Speech decoders can get stuck. Keep a phrase repeated at the end only once."""
    for n in range(1, max_n + 1):
        k = 1
        while len(words) >= n * (k + 1) and [w[2] for w in words[-n * (k + 1):-n * k or None]] == [w[2] for w in words[-n:]]:
            k += 1
        if k >= repeats:
            return words[:len(words) - n * (k - 1)]
    return words


def split_long(audio, a, b, limit=CHUNK_S * SR, frame=SR // 50):
    """Cut a pause-free stretch into pieces of at most `limit` samples, each at its quietest 20 ms."""
    out = []
    while b - a > limit:
        lo = a + limit // 2
        n = (a + limit - lo) // frame
        energy = (audio[lo:lo + n * frame].reshape(n, frame) ** 2).mean(1)
        cut = lo + int(energy.argmin()) * frame + frame // 2
        out.append((a, cut))
        a = cut
    return out + [(a, b)]


class Speech:
    def __init__(self):
        self.model = transcribe_cpp.Model(MODELS / os.getenv("ASR_FILE", "asr.gguf"), backend="cpu")
        self.session = self.model.session(n_threads=THREADS)
        self.vad_model = str(MODELS / "silero_vad.onnx")
        self.voice = sherpa_onnx.SpeakerEmbeddingExtractor(
            sherpa_onnx.SpeakerEmbeddingExtractorConfig(model=str(MODELS / "titanet-small.onnx"), num_threads=THREADS))

    def segments(self, audio):
        """(start, end) samples of speech."""
        c = sherpa_onnx.VadModelConfig()
        c.silero_vad.model = self.vad_model
        c.silero_vad.min_silence_duration = 0.4
        c.silero_vad.max_speech_duration = CHUNK_S - 5
        c.sample_rate = SR
        vad = sherpa_onnx.VoiceActivityDetector(c, buffer_size_in_seconds=300)
        out, step = [], c.silero_vad.window_size

        def drain():
            while not vad.empty():
                out.append((vad.front.start, vad.front.start + len(vad.front.samples)))
                vad.pop()
        for i in range(0, len(audio), step):
            vad.accept_waveform(audio[i:i + step])
            drain()
        vad.flush()
        drain()
        return [(max(0, a), min(b, len(audio))) for a, b in out]

    def speakers(self, audio, segs, n=None):
        hop = cl.HOP_S
        spans = list(cl.windows(segs, int(hop * SR)))
        while len(spans) > cl.MAX_WINDOWS and hop < cl.MAX_HOP_S:
            hop = min(cl.MAX_HOP_S, hop * 1.05 * len(spans) / cl.MAX_WINDOWS)
            spans = list(cl.windows(segs, int(hop * SR)))
        embs = []
        for a, b, _ in spans:
            s = self.voice.create_stream()
            s.accept_waveform(SR, audio[a:b])
            s.input_finished()
            embs.append(self.voice.compute(s))
        return cl.timeline(spans, np.array(embs).reshape(len(spans), self.voice.dim), segs, hop, n)

    def words(self, audio, language, vocabulary):
        kw = {"timestamps": "word"}
        if language:
            kw["language"] = language
        if vocabulary and self.model.supports("vocabulary"):
            kw["vocabulary"] = vocabulary
        try:
            r = self.session.run(audio, **kw)
        except transcribe_cpp.errors.OutputTruncated as e:
            r = getattr(e, "partial_result", None)
        if r is None:
            return []
        return trim_loop([(w.t0_ms / 1000, w.t1_ms / 1000, w.text.strip()) for w in r.words if w.text.strip()])

    def transcribe(self, paths, language=None, vocabulary=(), n_speakers=None, progress=lambda p: None):
        """paths: the parts of one recording, in order."""
        audio = np.concatenate([decode(p) for p in paths])
        segs = self.segments(audio)
        if not segs:
            return {"duration": round(len(audio) / SR, 1), "lines": []}
        chunks = []
        for a, b in [p for x in segs for p in split_long(audio, *x)]:
            if chunks and b - chunks[-1][0] <= CHUNK_S * SR:
                chunks[-1][1] = b
            else:
                chunks.append([a, b])
        who = self.speakers(audio, segs, n_speakers)
        lines = []
        for i, (a, b) in enumerate(chunks, 1):
            pad = np.zeros(SR // 2, np.float32)
            for s, e, w in self.words(np.concatenate([audio[a:b], pad]), language, list(vocabulary)):
                s, e = a / SR + s, a / SR + e
                spk = who.speaker_at((s + e) / 2) or 1
                last = lines[-1] if lines else None
                if last and last["speaker"] == spk and s - last["end"] < PAUSE_S and e - last["start"] < LINE_S \
                        and not (last["text"][-1] in ".?!؟" and s - last["start"] > 6):
                    last["end"], last["text"] = round(e, 2), f"{last['text']} {w}"
                else:
                    lines.append({"start": round(s, 2), "end": round(e, 2), "speaker": spk, "text": w})
            progress(i / len(chunks))
        for x in lines:
            x["text"] = re.sub(r"\s+", " ", x["text"]).strip()
        return {"duration": round(len(audio) / SR, 1), "lines": lines}
