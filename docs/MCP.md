# Connect an AI assistant to MEMORA AI

**Address:** `https://YOUR-PROJECT.supabase.co/functions/v1/mcp` (also shown in the app under Settings)

## Claude
1. Open Settings, then Connectors, and add a custom connector.
2. Paste the address and choose Connect.
3. Sign in with your MEMORA AI account, check the request and choose Allow.
4. Ask something like "What did we agree about the budget? Check MEMORA."

## What it can use
| Tool | What it does |
|---|---|
| `search` | Finds what was said, line by line |
| `summary_search` | Finds sessions by topic, decision or follow-up |
| `todo_search` | Lists or searches tasks and promises |
| `fetch` | Reads one full session |

## Access
- Sign-in uses OAuth 2.1. There are no keys to copy.
- An assistant sees only what the signed-in user can see, across all of that user's workspaces.
- It is read-only. The database refuses any write made with an assistant's sign-in.
- To disconnect, open the app's Settings and choose Disconnect. Access already issued can last until it expires, normally within an hour.
