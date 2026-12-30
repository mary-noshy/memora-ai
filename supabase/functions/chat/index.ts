// "Ask anything": retrieves with the caller's own permissions, answers only from what it found.
import { admin, aiServer, asCaller, hasAiConsent, json, llm, must } from '../_shared/supabase.ts'
import { RateLimited } from '../_shared/groq.ts'
import { askAi } from '../_shared/llm.ts'
import { findLines, type Hit } from '../_shared/find.ts'
import { ANSWER_PROMPT, answerInput, CHECK_PROMPT, checkInput, isOverview, needsCheck, quotesOnly, type Source, UNSURE, validateAnswer } from '../_shared/answer.ts'

const EXPAND_PROMPT = `Give search words for finding the answer to a question in conversation transcripts.
Include synonyms, in BOTH English and Arabic. Return JSON: {"words": ["up to 12 words"]}`

Deno.serve(async (req) => {
  if (req.method !== 'POST') return json({ error: 'method_not_allowed' }, 405)
  const caller = await asCaller(req)
  if (!caller || caller.isAssistant) return json({ error: 'sign_in_required' }, 401)
  const body = await req.json().catch(() => ({}))
  const question = typeof body.question === 'string' ? body.question.trim().slice(0, 1000) : ''
  const ws = String(body.workspace_id ?? '')
  if (!question) return json({ error: 'question_required' }, 400)
  const { db, userId } = caller
  const { data: space } = await db.from('workspaces').select('id').eq('id', ws).maybeSingle()
  if (!space) return json({ error: 'not_found' }, 404)
  if (!(await hasAiConsent(db, userId))) return json({ error: 'consent_required' }, 403)

  try {
    const earlier = must(await db.from('chat_messages').select('content').eq('workspace_id', ws).eq('role', 'user')
      .order('created_at', { ascending: false }).limit(2))!.map((m) => m.content).reverse()
    const ai = aiServer(), overview = isOverview(question)
    let { hits, strong, byWord } = await findLines(db, ai, question, ws, 10)
    const direct = strong // before earlier questions are mixed in
    const quotes = hits
    const more = async (q: string) => {
      const r = await findLines(db, ai, q, ws, 10)
      const known = new Set(hits.map((h) => `${h.session_id}:${h.segment_idx}`))
      const fresh = r.hits.filter((h: Hit) => !known.has(`${h.session_id}:${h.segment_idx}`))
      hits = r.strong && !strong ? [...fresh, ...hits] : [...hits, ...fresh]
      strong = strong || r.strong; byWord += r.byWord
    }
    // Follow-ups like "and when?" need the earlier question.
    if (earlier.length && (strong === false || hits.length < 3)) await more(`${earlier.at(-1)} ${question}`)
    let words = question
    // Without our AI server only words are compared, so ask for synonyms once.
    if (strong === null && hits.length < 3) {
      const x = await askAi(llm(), EXPAND_PROMPT, question, 400)
      if (Array.isArray(x.words)) { words = `${question} ${x.words.slice(0, 12).join(' ')}`; await more(words) }
    }
    const [found, latest, open] = await Promise.all([
      db.rpc('search_summaries', { q: words, ws, max_results: 4 }),
      db.from('sessions').select('id, title, started_at, summary, decisions').eq('workspace_id', ws).eq('status', 'ready')
        .not('summary', 'is', null).order('started_at', { ascending: false }).limit(5),
      db.from('tasks').select('title, kind, owner_name, due_date, session_id, source_segment_idx, sessions(title, started_at)')
        .eq('workspace_id', ws).eq('done', false).not('session_id', 'is', null).order('due_date', { nullsFirst: false }).limit(25),
    ])
    const summaries = must(found) as any[], recent = must(latest)!, tasks = must(open)! as any[]

    const sources: Source[] = [], seen = new Set<string>()
    let size = 0
    const add = (kind: string, s: Omit<Source, 'ref'>) => {
      const key = `${kind}:${s.session_id}:${s.segment_idx}:${kind === 'line' ? '' : s.text}`
      if (!s.text || seen.has(key) || size + s.text.length > 9000) return
      seen.add(key); size += s.text.length
      sources.push({ ...s, ref: `S${sources.length + 1}` })
    }
    if (overview) {
      for (const t of tasks) {
        add('task', { session_id: t.session_id, segment_idx: t.source_segment_idx, title: t.sessions.title, date: t.sessions.started_at.slice(0, 10),
          text: `Open ${t.kind === 'commitment' ? 'promise' : 'task'}: ${t.title}${t.owner_name ? `, by ${t.owner_name}` : ''}${t.due_date ? `, due ${t.due_date}` : ''}` })
      }
      for (const s of recent) for (const d of s.decisions) {
        add('decision', { session_id: s.id, segment_idx: d.segment_idx, title: s.title, date: s.started_at.slice(0, 10), text: `Decision: ${d.text}` })
      }
    }
    // Each hit brings the lines around it: in fast talk an answer is spread over several short lines.
    const top = hits.slice(0, 10)
    const windows = await Promise.all(top.map((h) =>
      db.from('segments').select('idx, text').eq('session_id', h.session_id)
        .gte('idx', h.segment_idx - 3).lte('idx', h.segment_idx + 4).order('idx')))
    top.forEach((h, i) => add('line', {
      session_id: h.session_id, segment_idx: h.segment_idx, title: h.title, date: h.started_at.slice(0, 10),
      text: must(windows[i])!.map((g) => g.text).join(' '),
    }))
    for (const s of [...summaries, ...recent]) {
      add('summary', { session_id: s.session_id ?? s.id, segment_idx: null, title: s.title, date: s.started_at.slice(0, 10), text: s.summary ?? '' })
    }

    // Nothing matches by word, by meaning or by topic: say so without spending an AI call.
    const hopeless = strong === false && !byWord && !summaries.length && !overview
    let result
    try {
      const ask = () => askAi(llm(), ANSWER_PROMPT, answerInput(question, earlier, sources, new Date().toISOString().slice(0, 10)), 1500, fetch, 'medium')
      const raw = !sources.length || hopeless ? {} : await ask().catch(async (e) => {
        if (!(e instanceof RateLimited) || e.retryAfter > 15) throw e
        await new Promise((r) => setTimeout(r, e.retryAfter * 1000 + 500)) // the per-minute limit clears quickly
        return ask()
      })
      result = validateAnswer(raw, sources, question)
      if (result.found && needsCheck(result.answer)) {
        const check = await askAi(llm(), CHECK_PROMPT, checkInput(question, result.answer, result.citations, sources), 800, fetch, 'medium')
        if (check.supported !== true) result = { ...result, answer: UNSURE(question) }
      }
    } catch (e) {
      if (!direct) throw e
      console.error('answered with quotes only', e instanceof Error ? e.message : 'unknown')
      result = quotesOnly(question, quotes.map((h) => ({ ref: '', session_id: h.session_id, segment_idx: h.segment_idx,
        title: h.title, date: h.started_at.slice(0, 10), text: h.snippet })), e instanceof RateLimited)
    }
    const now = Date.now(), row = { workspace_id: ws, user_id: userId }
    must(await admin().from('chat_messages').insert([
      { ...row, role: 'user', content: question, citations: [], created_at: new Date(now).toISOString() },
      { ...row, role: 'assistant', content: result.answer, citations: result.citations, created_at: new Date(now + 1).toISOString() },
    ]))
    return json(result)
  } catch (e) {
    if (e instanceof RateLimited) return json({ error: 'busy', retry_after: e.retryAfter }, 429)
    console.error('chat failed', e instanceof Error ? e.message : 'unknown')
    return json({ error: 'failed' }, 500)
  }
})
