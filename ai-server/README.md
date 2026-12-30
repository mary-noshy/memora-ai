# MEMORA AI server

Transcription, speaker labels, search vectors and evidence ranking on one ordinary PC. No GPU and no paid API.

It saves no transcripts. Audio is deleted when a job ends, even if it fails. Results stay in memory until the backend deletes them, or are cleared after about an hour. **It does not know users or workspaces: the backend must check those before every call.**

## Run it on an office PC (Windows)

Needs Python 3.12, about 3 GB of free disk and, by estimate, 5 GB of free memory.

1. Copy this folder to the PC, outside OneDrive.
2. In PowerShell: `powershell -ExecutionPolicy Bypass -File .\start-office-pc.ps1`
3. The first run downloads about 1.7 GB and creates `.env` with a secret key. Put that key in the backend's settings as `AI_SERVER_KEY`. It also asks for the Supabase project address, the only place it may fetch audio from.
4. Turn off sleep while plugged in. Check `http://127.0.0.1:8000/health`.

## Connect the backend

The server listens only on the PC itself. If the backend runs elsewhere, use a tunnel, which needs no router changes:

- **Quick test:** `cloudflared tunnel --url http://127.0.0.1:8000`. The address changes at every start and Cloudflare offers it for testing only.
- **Demo:** a named Cloudflare Tunnel on a company subdomain, which keeps its address.

Put the address in the backend's settings as `AI_SERVER_URL`. Anyone can reach it, so the key is what protects it. Never put the key in the Android app.

## API

Every call except `/health` needs `Authorization: Bearer <AI_SERVER_KEY>`.

| Call | Send | Get |
|---|---|---|
| `POST /transcriptions` | form: `file`, optional `language` (`ar`, `en`), `speakers` (0 = estimate), `vocabulary` (see limits) | `id` |
| `POST /transcriptions/links` | `urls` (parts of one recording, in order, on `AUDIO_HOST`), optional `language` | `id` |
| `GET /transcriptions/{id}` | | `status`, `progress`, then `result.lines` with `start`, `end`, `speaker`, `text` |
| `DELETE /transcriptions/{id}` | after saving the result | |
| `POST /embed` | `texts`, `kind` (`query` or `passage`) | 384-number vectors |
| `POST /rank` | `question`, `passages` | best passages, `enough_evidence` |

After a restart, unknown jobs return 404: send the recording again.

## Known limits

- One recording at a time, up to about 3.5 hours (`MAX_TOTAL_MB`); others wait.
- `vocabulary` is accepted but has no effect with Cohere Transcribe 2.0, which does not support it. Give names and terms to the summary step instead, and let users edit transcripts.
- The evidence cutoff comes from 16 made-up questions. Tune `MIN_EVIDENCE_SCORE` on real recordings.

## Tests

`pip install -r requirements-dev.txt`, then `pytest`.
