"""MEMORA AI server. Only our backend calls it, with AI_SERVER_KEY. It stores no transcripts:
audio is deleted as soon as a job ends, and results stay in memory until fetched or for an hour."""
import hmac
import logging
import os
import queue
import tempfile
import threading
import time
import urllib.request
import uuid
from contextlib import asynccontextmanager
from typing import Literal
from urllib.parse import urlsplit

from fastapi import Depends, FastAPI, File, Form, Header, HTTPException, UploadFile
from pydantic import BaseModel, Field

KEY = os.environ.get("AI_SERVER_KEY", "")
MAX_MB = int(os.getenv("MAX_UPLOAD_MB", "200"))
MAX_TOTAL_MB = int(os.getenv("MAX_TOTAL_MB", "400"))  # one recording sent as links; about 3.5 hours of WAV
AUDIO_HOST = os.getenv("AUDIO_HOST", "")  # e.g. abc.supabase.co: the only place links may point to
KEEP_S = 3600
log = logging.getLogger("memora")
jobs, lock, todo = {}, threading.Lock(), queue.Queue(maxsize=int(os.getenv("MAX_QUEUE", "50")))
models = {}


def load():
    from search import Search
    from speech import Speech
    models["speech"], models["search"] = Speech(), Search()


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *_):
        return None


web = urllib.request.build_opener(NoRedirect)


def download(urls, paths):
    """Fetches the parts just before they are needed. `paths` is filled as we go, so the caller can always clean up."""
    size = 0
    for u in urls:
        fd, path = tempfile.mkstemp(prefix="memora-")
        paths.append(path)
        with os.fdopen(fd, "wb") as out, web.open(u, timeout=60) as r:
            while part := r.read(1 << 20):
                size += len(part)
                if size > MAX_TOTAL_MB << 20:
                    raise ValueError("too large")
                out.write(part)


def work():
    while True:
        job, paths, urls, opts = todo.get()
        try:
            jobs[job]["status"] = "running"
            download(urls, paths)
            r = models["speech"].transcribe(paths, **opts, progress=lambda p: jobs[job].update(progress=round(p, 2)))
            jobs[job].update(status="done", progress=1, result=r)
        except Exception as e:  # one bad file must not stop the queue; never log its content
            log.error("job %s failed: %s", job, type(e).__name__)
            jobs[job].update(status="failed", error="This recording could not be transcribed.")
        finally:
            jobs[job]["ended"] = time.time()
            for p in paths:
                os.unlink(p)
            todo.task_done()


@asynccontextmanager
async def life(_):
    if len(KEY) < 24:
        raise RuntimeError("Set AI_SERVER_KEY to a random value of at least 24 characters.")
    load()
    threading.Thread(target=work, daemon=True).start()
    yield


def auth(authorization: str = Header("")):
    if not hmac.compare_digest(authorization.encode(), f"Bearer {KEY}".encode()):
        raise HTTPException(401, "Wrong or missing key.")


app = FastAPI(title="MEMORA AI server", lifespan=life, docs_url=None, redoc_url=None, openapi_url=None)
private = [Depends(auth)]


@app.get("/health")
def health():
    return {"ok": True, "queued": todo.qsize()}


def enqueue(paths, urls, language, vocabulary=(), speakers=0):
    now, job = time.time(), uuid.uuid4().hex
    with lock:
        for k in [k for k, v in jobs.items() if v.get("ended", now) < now - KEEP_S]:
            del jobs[k]
        jobs[job] = {"status": "queued", "progress": 0}
    words = [w.strip() for w in vocabulary if w.strip()]
    try:
        todo.put_nowait((job, paths, urls, {"language": language or None, "vocabulary": words, "n_speakers": speakers or None}))
    except queue.Full:
        jobs.pop(job, None)
        raise HTTPException(503, "Too many recordings are waiting. Try again soon.")
    return job


@app.post("/transcriptions", status_code=202, dependencies=private)
def start(file: UploadFile = File(), language: Literal["", "ar", "en"] = Form(""),
          vocabulary: str = Form("", max_length=2000), speakers: int = Form(0, ge=0, le=8)):
    """vocabulary: comma-separated names and terms. speakers: 0 estimates the number."""
    fd, path = tempfile.mkstemp(prefix="memora-")
    try:
        size = 0
        with os.fdopen(fd, "wb") as out:
            while part := file.file.read(1 << 20):
                size += len(part)
                if size > MAX_MB << 20:
                    raise HTTPException(413, f"The file is larger than {MAX_MB} MB.")
                out.write(part)
        return {"id": enqueue([path], [], language, vocabulary.split(","), speakers)}
    except BaseException:
        os.path.exists(path) and os.unlink(path)
        raise


class Links(BaseModel):
    urls: list[str] = Field(min_length=1, max_length=100)
    language: Literal["", "ar", "en"] = ""


@app.post("/transcriptions/links", status_code=202, dependencies=private)
def start_links(b: Links):
    """The parts of ONE recording, in order, as short-lived links. Joined, so a speaker keeps one label throughout."""
    if not AUDIO_HOST:
        raise HTTPException(400, "AUDIO_HOST is not set on this server.")
    for u in map(urlsplit, b.urls):
        if u.scheme != "https" or u.netloc != AUDIO_HOST:
            raise HTTPException(400, "Links must point to the configured audio storage.")
    return {"id": enqueue([], b.urls, b.language)}


@app.get("/transcriptions/{job}", dependencies=private)
def status(job: str):
    if job not in jobs:
        raise HTTPException(404, "Unknown job. If the server restarted, send the recording again.")
    return {k: v for k, v in jobs[job].items() if k != "ended"}


@app.delete("/transcriptions/{job}", status_code=204, dependencies=private)
def forget(job: str):
    """Call this once the result is saved."""
    if jobs.get(job, {}).get("status") in ("queued", "running"):
        raise HTTPException(409, "Still working on it.")
    jobs.pop(job, None)


class Texts(BaseModel):
    texts: list[str] = Field(min_length=1, max_length=256)
    kind: Literal["query", "passage"]


class Rank(BaseModel):
    question: str = Field(min_length=1, max_length=2000)
    passages: list[str] = Field(max_length=100)
    top: int = Field(6, ge=1, le=20)


@app.post("/embed", dependencies=private)
def embed(b: Texts):
    return {"vectors": models["search"].embed(b.texts, b.kind)}


@app.post("/rank", dependencies=private)
def rank(b: Rank):
    return models["search"].rank(b.question, b.passages, b.top)
