// Turns uploaded audio into a transcript, summary, tasks and suggestions. Safe to call repeatedly.
import { admin, aiServer, asCaller, groqSpeechKey, hasAiConsent, llm, json, must, type SupabaseClient } from '../_shared/supabase.ts'
import { RateLimited, transcribe } from '../_shared/groq.ts'
import { askAi, cloudflareJson } from '../_shared/llm.ts'
import { speechStep } from '../_shared/speech_job.ts'
import type { AiServer } from '../_shared/ai_server.ts'
import { chunk, EXTRACT_PROMPT, extractInput, keepChosen, MERGE_PROMPT, mergeInput, validateNotes, WHOLE_CHARS } from '../_shared/extract.ts'

declare const EdgeRuntime: { waitUntil(p: Promise<unknown>): void }
const LEASE_SECONDS = 170 // longer than the 150 s a function may live
const BUDGET_MS = 90_000  // start no new AI step after this
const MAX_ATTEMPTS = 5
const IDX_PER_PART = 10_000
const inSeconds = (s: number) => new Date(Date.now() + s * 1000).toISOString()

/** Tries our AI server. Returns true when the whole transcript is saved, false to use the backup, or a wait. */
async function ownSpeech(db: SupabaseClient, ai: AiServer, s: any, parts: any[], hasBackup: boolean): Promise<boolean | { wait: number; progress?: number }> {
  const step = await speechStep(ai,
    must(await db.from('speech_jobs').select('job_id, failures, down_since').eq('session_id', s.id).maybeSingle()),
    async () => must(await db.storage.from('audio').createSignedUrls(parts.map((p) => p.path), 6 * 3600))!.map((x) => {
      if (x.error || !x.signedUrl) throw new Error('Audio is missing')
      return x.signedUrl
    }),
    s.spoken, async (row) => void must(await db.from('speech_jobs').upsert({ session_id: s.id, ...row })), hasBackup)
  if (step.next === 'backup') return false
  if (step.next === 'wait') return { wait: step.seconds, progress: step.progress }
  must(await db.from('segments').delete().eq('session_id', s.id))
  const rows = step.result.lines.map((l, i) => ({ session_id: s.id, workspace_id: s.workspace_id, idx: i, text: l.text,
    speaker: l.speaker, start_seconds: l.start, end_seconds: l.end }))
  for (let i = 0; i < rows.length; i += 500) must(await db.from('segments').insert(rows.slice(i, i + 500)))
  must(await db.from('sessions').update({ progress: 1, language: { mixed: 'ar', english: 'en' }[s.spoken as string] ?? null,
    ...(!s.duration_seconds && { duration_seconds: Math.round(step.result.duration) }) }).eq('id', s.id))
  must(await db.from('audio_parts').update({ transcribed_at: new Date().toISOString() }).eq('session_id', s.id))
  must(await db.from('speech_jobs').delete().eq('session_id', s.id))
  await ai.forget(step.job).catch(() => {}) // it forgets by itself within about an hour anyway
  return true
}

/** Adds search-by-meaning vectors to lines without them. Not essential: word search works meanwhile, and the scheduler retries. */
async function fillVectors(db: SupabaseClient, ai: AiServer | null, session: string | null, batches: number) {
  if (!ai) return
  try {
    for (let i = 0; i < batches; i++) {
      let q = db.from('segments').select('id, text').is('embedding', null)
      if (session) q = q.eq('session_id', session)
      const rows = must(await q.limit(64))!
      if (!rows.length) return
      const vectors = await ai.embed(rows.map((r) => r.text), 'passage')
      must(await db.rpc('set_embeddings', { ids: rows.map((r) => r.id), vectors }))
    }
  } catch (e) { console.error('vectors postponed', e instanceof Error ? e.message : 'unknown') }
}

async function run(db: SupabaseClient, id: string) {
  // Claim the session atomically so two callers never process it together.
  const [s] = must(await db.rpc('claim_session', { session: id, lease_seconds: LEASE_SECONDS })) as any[]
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

    const ai = aiServer(), backup = groqSpeechKey()
    // Once the backup has begun a recording it finishes it, so one transcript never mixes both.
    if (ai && parts.every((p) => !p.transcribed_at)) {
      const own = await ownSpeech(db, ai, s, parts, !!backup)
      if (typeof own === 'object') {
        must(await db.from('sessions').update({ next_attempt_at: inSeconds(own.wait),
          ...(own.progress !== undefined && { progress: own.progress }) }).eq('id', id))
        return
      }
      if (own) for (const p of parts) p.transcribed_at = 'saved'
    }
    for (const p of parts.filter((p) => !p.transcribed_at)) {
      if (!backup) throw new Error('No transcription service is set up')
      if (Date.now() > deadline) return void (await requeue(0))
      const audio = must(await db.storage.from('audio').download(p.path))!
      const heard = await transcribe(backup, audio, p.path.split('/').pop()!, s.spoken)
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
    const lines: { idx: number; text: string; speaker: number | null }[] = []
    for (let from = 0; ; from += 1000) { // the API returns at most 1000 rows at a time
      const page = must(await db.from('segments').select('idx, text, speaker').eq('session_id', id).order('idx').range(from, from + 999))!
      lines.push(...page)
      if (page.length < 1000) break
    }
    if (!lines.length) {
      must(await db.from('sessions').update({ status: 'ready', title: 'No speech detected', next_attempt_at: null }).eq('id', id))
      return
    }

    const ask = llm(), day = s.started_at.slice(0, 10)
    let chunks = chunk(lines), notes = s.chunk_notes as ReturnType<typeof validateNotes>[]
    if (ask.cloudflare && chunks.length > 1 && !notes.length && lines.reduce((n, l) => n + l.text.length, 0) <= WHOLE_CHARS) {
      try {
        notes = [validateNotes(await cloudflareJson(ask.cloudflare, EXTRACT_PROMPT, extractInput(lines, day), 6000, 60), lines, day)]
        chunks = [lines]
      } catch (e) { console.error('one-call summary failed, reading in parts', e instanceof Error ? e.message : 'unknown') }
    }
    while (notes.length < chunks.length) {
      if (Date.now() > deadline) return void (await requeue(0))
      const c = chunks[notes.length]
      notes.push(validateNotes(await askAi(ask, EXTRACT_PROMPT, extractInput(c, day, notes.flatMap((n) => n.decisions.map((d) => d.text)))), c, day))
      must(await db.from('sessions').update({ chunk_notes: notes }).eq('id', id))
    }
    let { title, summary } = notes[0], kept = keepChosen(notes, {})
    if (notes.length > 1) {
      const m = await askAi(ask, MERGE_PROMPT, mergeInput(notes), 2000, fetch, 'medium')
      if (typeof m.title === 'string') title = m.title.slice(0, 120)
      if (typeof m.summary !== 'string') throw new Error('AI returned no summary')
      summary = m.summary; kept = keepChosen(notes, m)
    }

    const where = { session_id: id, workspace_id: s.workspace_id }
    must(await db.from('tasks').delete().eq('session_id', id))
    must(await db.from('suggestions').delete().eq('session_id', id))
    const tasks = kept.tasks, suggestions = notes.flatMap((n) => n.suggestions).slice(0, 5)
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
      decisions: kept.decisions, follow_ups: kept.follow_ups,
    }).eq('id', id))
    await fillVectors(db, ai, id, 20)
  } catch (e) {
    if (e instanceof RateLimited) return void (await requeue(e.retryAfter + 2)) // waiting is not a failure
    const attempts = s.attempts + 1
    if (attempts >= MAX_ATTEMPTS) await db.from('speech_jobs').delete().eq('session_id', id) // a retry starts clean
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
      .or(`next_attempt_at.is.null,next_attempt_at.lte.${new Date().toISOString()}`).order('next_attempt_at', { nullsFirst: true }).limit(4))!
    EdgeRuntime.waitUntil(Promise.all([...due.map((s) => run(db, s.id)), fillVectors(db, aiServer(), null, 4)]))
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
