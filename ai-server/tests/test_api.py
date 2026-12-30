"""API behaviour with stand-in models, so it runs anywhere in seconds."""
import io
import os
import sys
import time
from pathlib import Path

os.environ["AI_SERVER_KEY"] = "k" * 32
sys.path.insert(0, str(Path(__file__).parents[1]))
import pytest
from fastapi.testclient import TestClient

import main

H = {"Authorization": "Bearer " + "k" * 32}
seen = []


class FakeSpeech:
    def transcribe(self, paths, progress, **o):
        seen.append((paths[0], o))
        if open(paths[0], "rb").read() == b"bad":
            raise ValueError("secret words")
        return {"duration": 1, "lines": []}


@pytest.fixture
def api(monkeypatch):
    monkeypatch.setattr(main, "load", lambda: main.models.update(speech=FakeSpeech()))
    with TestClient(main.app) as c:
        yield c


def finish(api, job):
    for _ in range(100):
        r = api.get(f"/transcriptions/{job}", headers=H).json()
        if r["status"] in ("done", "failed"):
            main.todo.join()
            return r
        time.sleep(.02)


@pytest.mark.parametrize("m,u", [("post", "/transcriptions"), ("get", "/transcriptions/x"), ("delete", "/transcriptions/x"), ("post", "/transcriptions/links"), ("post", "/embed"), ("post", "/rank")])
def test_key_required(api, m, u):
    assert getattr(api, m)(u).status_code == 401
    assert getattr(api, m)(u, headers={"Authorization": "Bearer no"}).status_code == 401


@pytest.mark.parametrize("data,want", [(b"ok", "done"), (b"bad", "failed")])
def test_audio_deleted_and_errors_are_generic(api, data, want):
    job = api.post("/transcriptions", headers=H, files={"file": data}, data={"vocabulary": "Nour, OTP"}).json()["id"]
    r = finish(api, job)
    assert r["status"] == want and "secret" not in str(r)
    assert not os.path.exists(seen[-1][0]) and seen[-1][1]["vocabulary"] == ["Nour", "OTP"]
    assert api.delete(f"/transcriptions/{job}", headers=H).status_code == 204
    assert api.get(f"/transcriptions/{job}", headers=H).status_code == 404


def test_too_large(api, monkeypatch):
    monkeypatch.setattr(main, "MAX_MB", 0)
    n = len(main.jobs)
    assert api.post("/transcriptions", headers=H, files={"file": b"x"}).status_code == 413 and len(main.jobs) == n


def test_links_are_joined_in_order_and_only_from_our_storage(api, monkeypatch):
    got, asked = [], []
    monkeypatch.setattr(FakeSpeech, "transcribe", lambda self, paths, progress, **o: got.extend((p, open(p, "rb").read()) for p in paths) or {"duration": 1, "lines": []})
    monkeypatch.setattr(main.web, "open", lambda u, timeout: asked.append(u) or io.BytesIO(u[-1:].encode()))
    send = lambda *urls: api.post("/transcriptions/links", headers=H, json={"urls": urls})
    monkeypatch.setattr(main, "AUDIO_HOST", "")
    assert send("https://a.supabase.co/1").status_code == 400
    monkeypatch.setattr(main, "AUDIO_HOST", "a.supabase.co")
    for bad in ("http://a.supabase.co/1", "https://127.0.0.1/1", "https://a.supabase.co@evil.com/1", "https://a.supabase.co.evil.com/1", "file:///etc/passwd"):
        assert send(bad).status_code == 400
    assert asked == []
    r = finish(api, send("https://a.supabase.co/1", "https://a.supabase.co/2").json()["id"])
    assert r["status"] == "done" and [b for _, b in got] == [b"1", b"2"]
    assert not any(os.path.exists(p) for p, _ in got)


def test_failed_or_oversized_download_leaves_no_audio(api, monkeypatch):
    monkeypatch.setattr(main, "AUDIO_HOST", "a.supabase.co")
    made = []
    real = main.tempfile.mkstemp
    monkeypatch.setattr(main.tempfile, "mkstemp", lambda **k: made.append(real(**k)) or made[-1])
    monkeypatch.setattr(main, "MAX_TOTAL_MB", 0)
    monkeypatch.setattr(main.web, "open", lambda u, timeout: io.BytesIO(b"x"))
    assert finish(api, api.post("/transcriptions/links", headers=H, json={"urls": ["https://a.supabase.co/1"]}).json()["id"])["status"] == "failed"
    assert made and not any(os.path.exists(p) for _, p in made)
