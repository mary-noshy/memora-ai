# MEMORA AI

A phone app that records conversations, turns them into transcripts, summaries and tasks, and answers questions about them later. It handles Arabic and English, including both in one sentence.

**Status:** in development. The Android app builds and opens. The server has not been deployed yet, so recording, AI processing, chat and MCP are untested end to end. The iPhone version has not been built yet.

| Folder | Contents |
|---|---|
| `app/` | Flutter app for Android and iOS |
| `supabase/` | Database, access rules and server functions, including the MCP server |
| `ai-server/` | Transcription, speaker labels and search by meaning, on an office PC without a GPU |
| `web/` | Assistant approval page, password reset, privacy policy and terms |
| `tests/` | Database access and server logic tests |
| `docs/` | [Server setup](docs/SETUP.md), [how it works](docs/ARCHITECTURE.md) and [connecting Claude](docs/MCP.md) |

## Run the app
Needs Flutter 3.50.4, Java 17 and the Android SDK.

1. Follow [docs/SETUP.md](docs/SETUP.md) to set up the server.
2. Copy `app/env.example.json` to `app/env.json` and fill it in.
3. Build and install:

```
cd app
flutter pub get
flutter build apk --release --dart-define-from-file=env.json
flutter install
```

Without `app/android/key.properties`, builds are signed with a test key that the Play Store does not accept.

## Run the tests
Needs Node 24 or newer.

```
cd app && flutter test
cd ../tests/db && npm ci && node --test
cd ../functions && npm ci && node --test
cd ../../ai-server && pip install -r requirements-dev.txt && pytest
```

## Secrets
Never commit `supabase/.env`, `app/env.json`, `key.properties` or signing keys. Git already ignores them.
