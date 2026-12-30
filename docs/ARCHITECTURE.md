# How MEMORA AI works

```mermaid
flowchart LR
  App[Android app] -->|audio, then text| SB[Supabase: login, database, storage, functions]
  SB -->|short-lived audio links, text| PC[AI server on the office PC]
  PC -->|transcript, speakers, search results| SB
  SB -->|text only| CF[Cloudflare Gemma 4]
  SB -.->|backup: audio and text| GQ[Groq]
  Claude[Claude] -->|read-only MCP, user's own login| SB
```

## A recording
1. The app saves audio on the phone in parts of about five minutes and uploads them when it can. Nothing starts until the user confirms that participants know.
2. The `process` function gives the AI server links to the parts. It joins them, so each voice keeps one label, and returns lines with times and speakers.
3. The transcript is saved and the audio deleted, unless the user chose to keep it.
4. One AI call reads the whole transcript and returns the summary, decisions, follow-ups, tasks and suggestions. If that call fails, the transcript is read in parts.
5. Every decision and task must quote its line. Items whose quote is not in the transcript are dropped.

A scheduler runs every minute, so work continues with the phone locked and restarts after a failure.

## A question
1. Lines are found by word and by meaning, then ranked. This runs on our own server.
2. If nothing matches, the answer is "not found" and no AI is called.
3. Otherwise one AI call writes the answer. It must quote its sources, or it is replaced by "not found".

## Who can see what
Database rules (row level security) decide access, not the app. Users reach only workspaces they belong to; personal and business are separate workspaces. A sign-in made for an assistant can read but never write. The AI server knows nothing about users: only the functions can call it, with a secret key, after checking access.

## When something is unavailable
| Unavailable | What happens |
|---|---|
| Internet on the phone | Recordings wait on the phone |
| Office PC | Recordings wait five minutes, then go to Groq unless that is off. Search uses words only |
| Cloudflare, or its daily allowance | Groq writes summaries and answers |
| Cloudflare and Groq | Chat shows the exact words found; summaries wait |

## Cost
Every service is on a free plan with no card on file, so a limit pauses or slows work and does not create a bill.
