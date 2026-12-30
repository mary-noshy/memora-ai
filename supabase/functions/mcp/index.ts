// MCP endpoint: https://<project>.supabase.co/functions/v1/mcp
import { aiServer, asCaller, json, must, projectUrl } from '../_shared/supabase.ts'
import { findLines } from '../_shared/find.ts'
import { handleRpc, type Memory } from '../_shared/mcp.ts'

const META = '/.well-known/oauth-protected-resource'
const cors = {
  'access-control-allow-origin': '*', 'access-control-allow-methods': 'GET, POST, OPTIONS',
  'access-control-allow-headers': 'authorization, content-type, accept, mcp-protocol-version, mcp-session-id',
  'access-control-expose-headers': 'www-authenticate',
}

Deno.serve(async (req) => {
  const resource = `${projectUrl()}/functions/v1/mcp`
  if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers: cors })
  if (req.method === 'GET' && new URL(req.url).pathname.endsWith(META)) {
    return json({
      resource, resource_name: 'MEMORA AI', authorization_servers: [`${projectUrl()}/auth/v1`],
      bearer_methods_supported: ['header'],
    }, 200, cors)
  }
  const caller = await asCaller(req)
  if (!caller) {
    return json({ error: 'sign_in_required' }, 401,
      { ...cors, 'www-authenticate': `Bearer resource_metadata="${resource}${META}"` })
  }
  if (req.method !== 'POST') return json({ error: 'method_not_allowed' }, 405, { ...cors, allow: 'POST' })

  const { db } = caller // the caller's own token: row level security limits every query below
  const link = <T extends { session_id: string }>(r: T) => ({ id: r.session_id, ...r })
  const memory: Memory = {
    search: async (q, ws, n) => (await findLines(db, aiServer(), q, ws, n)).hits.map(link),
    summarySearch: async (q, ws, n) => (must(await db.rpc('search_summaries', { q, ws, max_results: n })) as any[]).map(link),
    todoSearch: async (q, ws, status, n) => {
      let query = db.from('tasks').select('id, title, kind, owner_name, due_date, done, session_id, workspace_id, created_at')
      if (ws) query = query.eq('workspace_id', ws)
      if (status !== 'all') query = query.eq('done', status === 'done')
      for (const w of q.split(/\s+/).filter(Boolean).slice(0, 6)) query = query.ilike('title', `%${w.replace(/[%_\\]/g, '\\$&')}%`)
      return must(await query.order('due_date', { nullsFirst: false }).limit(n))!
    },
    fetch: async (id) => {
      const s = must(await db.from('sessions').select(
        'id, title, workspace_id, started_at, duration_seconds, language, status, summary, decisions, follow_ups, speaker_names, tasks(title, kind, owner_name, due_date, done)')
        .eq('id', id).maybeSingle())
      if (!s) return null
      const transcript: unknown[] = []
      for (let from = 0; ; from += 1000) {
        const page = must(await db.from('segments').select('idx, start_seconds, speaker, text').eq('session_id', id).order('idx').range(from, from + 999))!
        transcript.push(...page)
        if (page.length < 1000) return { ...s, transcript }
      }
    },
  }
  const msg = await req.json().catch(() => null)
  const reply = await handleRpc(msg, memory)
  return reply ? json(reply, 200, cors) : new Response(null, { status: 202, headers: cors })
})
