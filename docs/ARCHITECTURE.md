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
5. Every decision and task must quote its line. Items whose quote is not in the transcript are dropped, and so is a deadline when nobody said a date nearby.

A scheduler runs every minute, so work continues with the phone locked and restarts after a failure.

## A question
1. Lines are found by word and by meaning, then ranked. This runs on our own server.
2. If nothing matches, the answer is "not found" and no AI is called.
3. Otherwise one AI call writes the answer. It must quote its sources, or it is replaced by "not found". An answer with a number gets a second check. If that fails, the user sees only the original words.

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

## Tested on real recordings
30 December 2026, with the office PC's speech model. Error rates ignore spelling variants and filler words.

| Recording | Words wrong | Time to transcribe |
|---|---|---|
| [ArzEn](https://huggingface.co/datasets/marioraafat10/arzen-clean) interview C03-R02: Egyptian Arabic, 23% English, 16.6 minutes | 23% | 4.4 minutes |
| Same, first 4.5 minutes only | 31%, against 56% for Groq Whisper | |
| [AMI](https://groups.inf.ed.ac.uk/ami/corpus/) meeting ES2002d: four people, English, 43.7 minutes | 19% | about 10.5 minutes |

Cloudflare Gemma then wrote the notes. It read each recording in one call, usually in 5 to 30 seconds. The AMI meeting used about 160 of the 10,000 free daily units, and a chat question about 20. Of 19 test questions, the five with no clear answer in the recordings were refused, and the other answers matched the lines they quote. Wording and the exact list of decisions vary a little between runs, so every decision, task and answer links to the line it came from.

In the AMI meeting, three of the four voices were followed well; the fourth was often mixed with the others. AMI is licensed CC BY 4.0 and ArzEn CC BY-SA 4.0.
