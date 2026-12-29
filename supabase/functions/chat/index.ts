// "Ask anything": retrieves with the caller's own permissions, answers only from what it found.
import { admin, asCaller, groqKey, hasAiConsent, json, must } from '../_shared/supabase.ts'
import { chatJson, RateLimited } from '../_shared/groq.ts'
import { ANSWER_PROMPT, answerInput, type Source, validateAnswer } from '../_shared/answer.ts'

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
    const find = async (q: string) => must(await db.rpc('search_memory', { q, ws, max_results: 10 })) as any[]
    let hits = await find(question)
    // Follow-ups like "and when?" need the earlier question; weak results get one round of synonyms.
    if (hits.length < 3 && earlier.length) hits = [...hits, ...(await find(`${question} ${earlier.at(-1)}`))]
    let words = question
    if (hits.length < 3) {
      const x = await chatJson(groqKey(), EXPAND_PROMPT, question, 400)
      if (Array.isArray(x.words)) words = `${question} ${x.words.slice(0, 12).join(' ')}`
      hits = [...hits, ...(await find(words))]
    }
    const [summaries, recent] = await Promise.all([
      db.rpc('search_summaries', { q: words, ws, max_results: 4 }),
      db.from('sessions').select('id, title, started_at, summary').eq('workspace_id', ws).eq('status', 'ready')
        .not('summary', 'is', null).order('started_at', { ascending: false }).limit(4), // "what happened this week?"
    ])

    const sources: Source[] = [], seen = new Set<string>()
    let size = 0
    const add = (s: Omit<Source, 'ref'>) => {
      const key = `${s.session_id}:${s.segment_idx}`
      if (seen.has(key) || size + s.text.length > 9000) return
      seen.add(key); size += s.text.length
      sources.push({ ...s, ref: `S${sources.length + 1}` })
    }
    // Each hit brings the lines around it: the answer is often the next sentence.
    const windows = await Promise.all(hits.slice(0, 10).map((h) =>
      db.from('segments').select('idx, text').eq('session_id', h.session_id)
        .gte('idx', h.segment_idx - 1).lte('idx', h.segment_idx + 2).order('idx')))
    hits.slice(0, 10).forEach((h, i) => add({
      session_id: h.session_id, segment_idx: h.segment_idx, title: h.title, date: h.started_at.slice(0, 10),
      text: must(windows[i])!.map((g) => g.text).join(' '),
    }))
    for (const s of [...must(summaries) as any[], ...must(recent)!]) {
      add({ session_id: s.session_id ?? s.id, segment_idx: null, title: s.title, date: s.started_at.slice(0, 10), text: s.summary ?? '' })
    }

    const raw = sources.length
      ? await chatJson(groqKey(), ANSWER_PROMPT, answerInput(question, earlier, sources, new Date().toISOString().slice(0, 10)), 1500)
      : {}
    const result = validateAnswer(raw, sources, question)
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
