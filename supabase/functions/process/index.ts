// Turns uploaded audio into a transcript, summary, tasks and suggestions. Safe to call repeatedly.
import { admin, asCaller, groqKey, hasAiConsent, json, must, type SupabaseClient } from '../_shared/supabase.ts'
import { chatJson, RateLimited, transcribe } from '../_shared/groq.ts'
import { chunk, EXTRACT_PROMPT, extractInput, MERGE_PROMPT, validateNotes } from '../_shared/extract.ts'

declare const EdgeRuntime: { waitUntil(p: Promise<unknown>): void }
const LEASE_SECONDS = 170 // longer than the 150 s a function may live
const BUDGET_MS = 90_000  // start no new AI step after this
const MAX_ATTEMPTS = 5
const IDX_PER_PART = 10_000
const inSeconds = (s: number) => new Date(Date.now() + s * 1000).toISOString()

async function run(db: SupabaseClient, id: string) {
  // Claim the session atomically so two callers never process it together.
  const s = must(await db.from('sessions')
    .update({ status: 'transcribing', next_attempt_at: inSeconds(LEASE_SECONDS), error: null })
    .eq('id', id).in('status', ['queued', 'transcribing', 'summarizing'])
    .or(`next_attempt_at.is.null,next_attempt_at.lte.${new Date().toISOString()}`)
    .select().maybeSingle())
  if (!s) return
  const deadline = Date.now() + BUDGET_MS
  const requeue = (seconds: number) =>
    db.from('sessions').update({ status: 'queued', next_attempt_at: inSeconds(seconds) }).eq('id', id)

  try {
    if (!(await hasAiConsent(db, s.user_id))) {
      must(await db.from('sessions').update({ status: 'failed', error: 'consent_required' }).eq('id', id))
      return
    }
    const parts = must(await db.from('audio_parts').select().eq('session_id', id).order('idx'))!
    if (!parts.length) throw new Error('No audio was uploaded')

    for (const p of parts.filter((p) => !p.transcribed_at)) {
      if (Date.now() > deadline) return void (await requeue(0))
      const audio = must(await db.storage.from('audio').download(p.path))!
      const heard = await transcribe(groqKey(), audio, p.path.split('/').pop()!, s.spoken)
      const base = p.idx * IDX_PER_PART
      must(await db.from('segments').delete().eq('session_id', id).gte('idx', base).lt('idx', base + IDX_PER_PART))
      if (heard.segments.length) {
        must(await db.from('segments').insert(heard.segments.map((h, i) => ({
          session_id: id, workspace_id: s.workspace_id, idx: base + i, text: h.text,
          start_seconds: Number(p.offset_seconds) + h.start, end_seconds: Number(p.offset_seconds) + h.end,
        }))))
      }
      must(await db.from('audio_parts').update({ transcribed_at: new Date().toISOString() })
        .eq('session_id', id).eq('idx', p.idx))
      if (heard.language) must(await db.from('sessions').update({ language: heard.language }).eq('id', id))
    }

    // Default: audio is gone as soon as the words are safe. A failed delete is retried, never ignored.
    if (!s.keep_audio && !s.audio_deleted_at) {
      must(await db.storage.from('audio').remove(parts.map((p) => p.path)))
      must(await db.from('sessions').update({ audio_deleted_at: new Date().toISOString() }).eq('id', id))
    }

    must(await db.from('sessions').update({ status: 'summarizing' }).eq('id', id))
    const lines: { idx: number; text: string }[] = []
    for (let from = 0; ; from += 1000) { // the API returns at most 1000 rows at a time
      const page = must(await db.from('segments').select('idx, text').eq('session_id', id).order('idx').range(from, from + 999))!
      lines.push(...page)
      if (page.length < 1000) break
    }
    if (!lines.length) {
      must(await db.from('sessions').update({ status: 'ready', title: 'No speech detected', next_attempt_at: null }).eq('id', id))
      return
    }

    const chunks = chunk(lines)
    const notes = s.chunk_notes as ReturnType<typeof validateNotes>[]
    while (notes.length < chunks.length) {
      if (Date.now() > deadline) return void (await requeue(0))
      const c = chunks[notes.length]
      notes.push(validateNotes(await chatJson(groqKey(), EXTRACT_PROMPT, extractInput(c, s.started_at.slice(0, 10))), c))
      must(await db.from('sessions').update({ chunk_notes: notes }).eq('id', id))
    }
    let { title, summary } = notes[0]
    if (notes.length > 1) {
      const m = await chatJson(groqKey(), MERGE_PROMPT, notes.map((n, i) => `Part ${i + 1}: ${n.summary}`).join('\n'))
      if (typeof m.title === 'string') title = m.title.slice(0, 120)
      if (typeof m.summary !== 'string') throw new Error('AI returned no summary')
      summary = m.summary
    }

    const where = { session_id: id, workspace_id: s.workspace_id }
    must(await db.from('tasks').delete().eq('session_id', id))
    must(await db.from('suggestions').delete().eq('session_id', id))
    const tasks = notes.flatMap((n) => n.tasks), suggestions = notes.flatMap((n) => n.suggestions).slice(0, 5)
    if (tasks.length) {
      must(await db.from('tasks').insert(tasks.map(({ text, segment_idx, ...t }) =>
        ({ ...where, ...t, title: text, source_segment_idx: segment_idx }))))
    }
    if (suggestions.length) {
      must(await db.from('suggestions').insert(suggestions.map(({ segment_idx, ...x }) =>
        ({ ...where, ...x, source_segment_idx: segment_idx }))))
    }
    must(await db.from('sessions').update({
      status: 'ready', next_attempt_at: null, attempts: 0, chunk_notes: [], summary,
      ...(s.title === 'New memory' && title && { title }), // never overwrite a title the user chose
      keywords: [...new Set(notes.flatMap((n) => n.keywords))].join(' '),
      decisions: notes.flatMap((n) => n.decisions), follow_ups: notes.flatMap((n) => n.follow_ups),
    }).eq('id', id))
  } catch (e) {
    if (e instanceof RateLimited) return void (await requeue(e.retryAfter + 2)) // waiting is not a failure
    const attempts = s.attempts + 1
    console.error('processing failed', id, attempts, e instanceof Error ? e.message : 'unknown')
    await db.from('sessions').update(attempts >= MAX_ATTEMPTS
      ? { status: 'failed', attempts, error: 'processing_failed' }
      : { status: 'queued', attempts, next_attempt_at: inSeconds(15 * 2 ** attempts) }).eq('id', id)
  }
}

Deno.serve(async (req) => {
  if (req.method !== 'POST') return json({ error: 'method_not_allowed' }, 405)
  const secret = Deno.env.get('CRON_SECRET')
  if (secret && req.headers.get('x-cron-secret') === secret) {
    const db = admin()
    const due = must(await db.from('sessions').select('id').in('status', ['queued', 'transcribing', 'summarizing'])
      .or(`next_attempt_at.is.null,next_attempt_at.lte.${new Date().toISOString()}`).order('created_at').limit(2))!
    EdgeRuntime.waitUntil(Promise.all(due.map((s) => run(db, s.id))))
    return json({ started: due.length }, 202)
  }
  const caller = await asCaller(req)
  if (!caller || caller.isAssistant) return json({ error: 'sign_in_required' }, 401)
  const { session_id } = await req.json().catch(() => ({}))
  const { data } = await caller.db.from('sessions').select('id, user_id').eq('id', String(session_id)).maybeSingle()
  if (!data || data.user_id !== caller.userId) return json({ error: 'not_found' }, 404)
  EdgeRuntime.waitUntil(run(admin(), data.id))
  return json({ started: true }, 202)
})
