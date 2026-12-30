// Finds transcript lines by word and by meaning, using the caller's own database permissions.
import type { AiServer } from './ai_server.ts'
import { must } from './must.ts'

export type Hit = { session_id: string; workspace_id: string; title: string; started_at: string
  segment_idx: number; start_seconds: number; snippet: string; score: number }
type Db = { rpc(name: string, args: object): PromiseLike<{ data: any; error: { message: string } | null }> }

/** `strong`: does some line really answer the question? Null when our AI server is off and only words were compared. */
export async function findLines(db: Db, ai: AiServer | null, q: string, ws: string | null, n: number):
  Promise<{ hits: Hit[]; strong: boolean | null; byWord: number }> {
  const words = must(await db.rpc('search_memory', { q, ws, max_results: Math.max(n, 20) })) as Hit[]
  const plain = { hits: words.slice(0, n), strong: null, byWord: words.length }
  if (!ai) return plain
  try {
    const [query_vector] = await ai.embed([q], 'query')
    const near = must(await db.rpc('match_segments', { query_vector, ws, max_results: 20 })) as Hit[]
    const id = (h: Hit) => `${h.session_id}:${h.segment_idx}`, matched = new Set(words.map(id))
    const all = [...words.slice(0, 20), ...near.filter((h) => !matched.has(id(h)))]
    if (!all.length) return { hits: [], strong: false, byWord: 0 }
    const r = await ai.rank(q, all.map((h) => h.snippet), 20)
    // A line that only seems close in meaning is kept only if the ranker agrees. Exact word matches always stay.
    const best = r.results.filter((x) => x.score >= r.min_score || matched.has(id(all[x.index])))
      .map((x) => ({ ...all[x.index], score: x.score }))
    const have = new Set(best.map(id))
    return { hits: [...best, ...words.filter((h) => !have.has(id(h)))].slice(0, n), strong: r.enough_evidence, byWord: words.length }
  } catch (e) {
    console.error('search by meaning failed', e instanceof Error ? e.message : 'unknown')
    return plain
  }
}
