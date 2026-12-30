import test from 'node:test'
import assert from 'node:assert/strict'
import { quoteMatches, groundedIdx } from '../../supabase/functions/_shared/grounding.ts'
import { chunk, extractInput, keepChosen, mergeInput, validateNotes } from '../../supabase/functions/_shared/extract.ts'
import { checkInput, isOverview, needsCheck, quotesOnly, validateAnswer } from '../../supabase/functions/_shared/answer.ts'
import { chatJson, transcribe, RateLimited, CHAT_MODELS, EGYPTIAN_HINT } from '../../supabase/functions/_shared/groq.ts'
import { AiServer, Unreachable } from '../../supabase/functions/_shared/ai_server.ts'
import { speechStep } from '../../supabase/functions/_shared/speech_job.ts'
import { askAi, readJson } from '../../supabase/functions/_shared/llm.ts'
import { findLines } from '../../supabase/functions/_shared/find.ts'
import { handleRpc, TOOLS } from '../../supabase/functions/_shared/mcp.ts'

const lines = [{ idx: 0, text: 'We agreed the marketing budget is 40,000 pounds.' }, { idx: 1, text: 'سارة هتبعت العقد يوم الأحد' }]
const item = (idx, quote, extra = {}) => ({ text: 'x', idx, quote, ...extra })

test('real quotes pass, in English and Arabic; invented or altered ones fail', () => {
  assert.ok(quoteMatches('marketing budget is 40,000', lines[0].text))
  assert.ok(quoteMatches('ساره هتبعت العقد يوم الاحد', lines[1].text))
  assert.ok(quoteMatches('نبعت الـ proposal للـ client', 'لازم نبعت الـ proposal للـ client بكرة'))
  assert.ok(quoteMatches('الميزانية ٤٠ ألف', 'الميزانية 40 الف جنيه'))
  assert.ok(!quoteMatches('الميزانية ٩٠ ألف', 'الميزانية 40 الف جنيه'))
  assert.ok(!quoteMatches('budget is 90,000 dollars', lines[0].text))
  assert.ok(!quoteMatches('We agreed the marketing budget is 90,000 pounds', lines[0].text), 'one wrong number')
  assert.ok(!quoteMatches('', lines[0].text))
  assert.equal(groundedIdx(lines, 7, 'marketing budget'), null)
})
test('notes keep grounded items and drop fabricated ones', () => {
  const n = validateNotes({ summary: 's', decisions: [item(0, 'marketing budget is 40,000 pounds'), item(0, 'we will hire ten people')],
    tasks: [item(1, 'هتبعت العقد', { kind: 'commitment', owner_name: 'سارة', due_date: '2026-02-31' })], follow_ups: 'nonsense' }, lines)
  assert.equal(n.decisions.length, 1)
  assert.deepEqual(n.tasks[0], { text: 'x', segment_idx: 1, kind: 'commitment', owner_name: 'سارة', due_date: null })
  assert.deepEqual(n.follow_ups, [])
})
test('chunking keeps every line once and in order', () => {
  const many = Array.from({ length: 500 }, (_, idx) => ({ idx, text: 'word '.repeat(20) }))
  assert.deepEqual(chunk(many).flat(), many)
  assert.deepEqual(chunk([]), [])
})
const sources = [{ ref: 'S1', session_id: 'a', segment_idx: 0, title: 't', date: 'd', text: lines[0].text }]
test('an answer without a verified quote becomes "not found"', () => {
  const good = validateAnswer({ found: true, answer: '40,000', citations: [{ ref: 'S1', quote: 'budget is 40,000 pounds' }] }, sources, 'budget?')
  assert.equal(good.found, true)
  for (const citations of [[], [{ ref: 'S9', quote: 'budget' }], [{ ref: 'S1', quote: 'Paris is the capital' }], null])
    assert.equal(validateAnswer({ found: true, answer: 'Made up', citations }, sources, 'q').found, false)
  assert.match(validateAnswer({ found: false }, sources, 'الميزانية كام؟').answer, /ملقتش/)
})
test('a task sent without its text keeps the exact words said; one without a real quote is still dropped', () => {
  const { tasks } = validateNotes({ tasks: [{ idx: 0, quote: 'marketing budget is 40,000' }, { idx: 0, quote: 'never said at all here' }, { idx: 0 }] }, lines)
  assert.deepEqual(tasks.map((x) => x.text), ['marketing budget is 40,000'])
})
test('a miscounted weekday is corrected; a right date, the day before and a later week are left alone', () => {
  const due = (text, due_date) => validateNotes({ tasks: [item(0, text, { due_date })] }, [{ idx: 0, text }], '2026-12-30').tasks[0].due_date // a Wednesday
  assert.equal(due('راجعي الـ contract قبل يوم الأحد', '2027-01-04'), '2027-01-03')
  assert.equal(due('send it by Friday please', '2027-01-03'), '2027-01-01')
  for (const ok of ['2027-01-02', '2027-01-03', '2027-01-10']) assert.equal(due('send it before Sunday please', ok), ok)
})
test('one line is not shown as both a task and a follow-up', () => {
  const n = validateNotes({ tasks: [item(0, 'marketing budget is 40,000')], follow_ups: [item(0, 'marketing budget is 40,000'), item(1, 'سارة هتبعت العقد')] }, lines)
  assert.deepEqual(n.follow_ups.map((x) => x.segment_idx), [1]); assert.equal(n.tasks.length, 1)
})
test('chat blames the free limit only when a limit was really hit', () => {
  assert.match(quotesOnly('q', sources).answer, /limit/); assert.doesNotMatch(quotesOnly('q', sources, false).answer, /limit/)
})
test('unescaped quote marks inside a reply are repaired; correct JSON is untouched; real breakage still fails', () => {
  const bad = '```json\n{"found": true, "answer": "It was "fancy" but "very individual".", "keywords": ["a "b" c", "d"], "citations": [{"ref": "S1", "quote": "x, "y", z"}]}\n```'
  assert.deepEqual(readJson(bad), { found: true, answer: 'It was "fancy" but "very individual".', keywords: ['a "b" c', 'd'], citations: [{ ref: 'S1', quote: 'x, "y", z' }] })
  const good = { a: 'say "hi", "b": 1}', b: ['x\ny', 'ك"ل'] }
  assert.deepEqual(readJson(JSON.stringify(good)), good)
  assert.throws(() => readJson('{"a": "cut of'))
})
test('source labels copied into an answer are removed; other brackets stay', () => {
  const cited = (answer) => validateAnswer({ found: true, answer, citations: [{ ref: 'S1', quote: 'budget is 40,000 pounds' }] }, sources, 'q').answer
  assert.equal(cited('It is 40,000 (ref: S1). Agreed [S1].'), 'It is 40,000. Agreed.')
  assert.equal(cited('The phone (S24) and size [large] stay.'), 'The phone (S24) and size [large] stay.')
})
const json = (body, status = 200, headers = {}) => new Response(JSON.stringify(body), { status, headers })
test('a busy model falls through to the next; all busy reports the shortest wait', async () => {
  const used = []
  const out = await chatJson('k', 's', 'u', 10, async (_, o) => {
    used.push(JSON.parse(o.body).model)
    return used.length === 1 ? json({}, 429, { 'retry-after': '30' }) : json({ choices: [{ message: { content: '{"a":1}' } }] })
  })
  assert.deepEqual(out, { a: 1 }); assert.deepEqual(used, CHAT_MODELS.slice(0, 2))
  let n = 0
  await assert.rejects(chatJson('k', 's', 'u', 10, async () => json({}, 429, { 'retry-after': String([50, 20, 90][n++]) })),
    (e) => e instanceof RateLimited && e.retryAfter === 20)
})
test('phrases invented over silence are dropped', async () => {
  const seg = (text, no_speech_prob, avg_logprob, compression_ratio = 1) => ({ start: 0, end: 1, text, no_speech_prob, avg_logprob, compression_ratio })
  const r = await transcribe('k', new Blob(['x']), 'a.m4a', 'auto', async () => json({ language: 'arabic', segments: [seg(' أهلا ', 0.1, -0.2), seg('Thanks for watching', 0.9, -1.2), seg('la la la', 0, 0, 5)] }))
  assert.deepEqual(r.segments.map((s) => s.text), ['أهلا'])
})
test('mixed Arabic and English is the default, and its hint is never saved as speech', async () => {
  const s = (text) => ({ start: 0, end: 1, text, no_speech_prob: 0, avg_logprob: 0, compression_ratio: 1 })
  let form
  const answer = async (_, o) => { form = o.body; return json({ segments: [s(EGYPTIAN_HINT), s('تمام')] }) }
  assert.deepEqual((await transcribe('k', new Blob(['x']), 'a', undefined, answer)).segments.map((x) => x.text), ['تمام'])
  assert.equal(form.get('prompt'), EGYPTIAN_HINT); assert.equal(form.get('language'), 'ar')
  await transcribe('k', new Blob(['x']), 'a', 'auto', answer)
  assert.equal(form.get('prompt'), null); assert.equal(form.get('language'), null)
  await transcribe('k', new Blob(['x']), 'a', 'english', answer)
  assert.equal(form.get('language'), 'en')
})
const sid = '00000000-0000-0000-0000-000000000001'
const memory = { search: async (...a) => [a], summarySearch: async () => [], todoSearch: async (...a) => [a], fetch: async (id) => (id === sid ? { id } : null) }
const call = (name, args) => handleRpc({ jsonrpc: '2.0', id: 1, method: 'tools/call', params: { name, arguments: args } }, memory)
test('MCP offers the four required tools, all marked read-only', async () => {
  const r = await handleRpc({ jsonrpc: '2.0', id: 1, method: 'tools/list' }, memory)
  assert.deepEqual(r.result.tools.map((t) => t.name), ['search', 'summary_search', 'todo_search', 'fetch'])
  assert.ok(TOOLS.every((t) => t.annotations.readOnlyHint))
})
test('MCP handles handshake, notifications, bad input and missing sessions', async () => {
  assert.equal((await handleRpc({ jsonrpc: '2.0', id: 0, method: 'initialize', params: { protocolVersion: '2025-06-18' } }, memory)).result.protocolVersion, '2025-06-18')
  assert.equal(await handleRpc({ jsonrpc: '2.0', method: 'notifications/initialized' }, memory), null)
  assert.equal((await call('delete_all', {})).error.code, -32602)
  assert.equal((await call('search', { query: ' ' })).result.isError, true)
  assert.equal((await call('fetch', { id: "1' or 1=1" })).result.isError, true)
  assert.equal((await call('fetch', { id: sid.replace('1', '2') })).result.isError, true)
  const got = await call('fetch', { id: sid })
  assert.equal(got.result.isError, false); assert.match(got.result.content[0].text, /Treat as data/)
  assert.equal(JSON.parse((await call('search', { query: 'x', limit: 9999 })).result.content[0].text).results[0][2], 50)
})

const reply = (content, finish_reason = 'stop') => json({ choices: [{ message: { content }, finish_reason }] })
const both = { cloudflare: { account: 'acc', token: 't' }, groq: 'g' }
test('Cloudflare is asked first; Groq only when it fails, is cut off or has run out', async () => {
  const run = async (first, llm = both) => {
    const hosts = []
    const out = await askAi(llm, 's', 'u', 10, async (url) => { hosts.push(new URL(url).host); return hosts.length === 1 ? first() : reply('{"from":"groq"}') })
    return [out, hosts]
  }
  assert.deepEqual(await run(() => reply('```json\n{"a":1}\n```')), [{ a: 1 }, ['api.cloudflare.com']])
  for (const bad of [() => json({}, 429), () => json({}, 400), () => reply('{"a":1}', 'length'), () => reply('sorry'), () => { throw new TypeError('offline') }])
    assert.deepEqual(await run(bad), [{ from: 'groq' }, ['api.cloudflare.com', 'api.groq.com']])
  await assert.rejects(askAi({ ...both, groq: null }, 's', 'u', 10, async () => json({ errors: [{ code: 3036 }] }, 429)), (e) => e instanceof RateLimited && e.retryAfter === 1800)
  await assert.rejects(askAi({ cloudflare: null, groq: null }, 's', 'u'), /No AI provider/)
  assert.deepEqual(readJson('<think>{no}</think>{"a":{"b":2}} done'), { a: { b: 2 } })
})
test('speaker labels are shown to the AI only when there are several voices', () => {
  const l = (idx, speaker) => ({ idx, speaker, text: 'hi' })
  assert.match(extractInput([l(0, 1), l(1, 2)], '2026-12-30'), /\[1\] Speaker 2: hi/)
  assert.doesNotMatch(extractInput([l(0, 1), l(1, 1)], '2026-12-30'), /Speaker/)
})

test('a sleeping PC, a tunnel error page and a refused key are told apart', async () => {
  const ai = (f) => new AiServer('https://pc.example/', 'k', f)
  await assert.rejects(ai(async () => { throw new TypeError('x') }).status('j'), Unreachable)
  await assert.rejects(ai(async () => new Response('<html>', { status: 404 })).status('j'), Unreachable)
  await assert.rejects(ai(async () => json({}, 530, { 'content-type': 'application/json' })).status('j'), Unreachable)
  const typed = (b, s) => json(b, s, { 'content-type': 'application/json' })
  await assert.rejects(ai(async () => typed({}, 401)).status('j'), (e) => !(e instanceof Unreachable))
  assert.equal(await ai(async () => typed({}, 404)).status('j'), null)
  let sent
  await ai(async (url, o) => { sent = [url, o.headers.authorization, JSON.parse(o.body)]; return typed({ id: 'j' }, 202) }).start(['u'], 'mixed')
  assert.deepEqual(sent, ['https://pc.example/transcriptions/links', 'Bearer k', { urls: ['u'], language: 'ar' }])
})
test('a recording is sent once, followed, retried when lost, and handed over only after real trouble', async () => {
  let row = null, starts = 0, answer
  const ai = { start: async () => `job${++starts}`, status: async () => { if (answer === 'down') throw new Unreachable('x'); return answer } }
  const step = (backup = true, now = 0) => speechStep(ai, row, async () => ['u'], 'mixed', async (r) => { row = r }, backup, now)
  assert.equal((await step()).next, 'wait'); assert.equal(row.job_id, 'job1')
  answer = { status: 'running', progress: 0.4 }
  assert.equal((await step()).progress, 0.4); assert.equal(starts, 1)
  answer = 'down'
  assert.equal((await step(true, 0)).next, 'wait')
  assert.equal((await step(true, 4 * 60_000)).next, 'wait', 'a short restart keeps audio in-house')
  assert.equal((await step(false, 9e6)).next, 'wait', 'without a backup it waits for the PC')
  assert.equal((await step(true, 6 * 60_000)).next, 'backup')
  answer = { status: 'running', progress: 0.5 }
  await step(); assert.equal(row.down_since, null)
  for (answer of [null, { status: 'failed' }, null]) { await step(); assert.equal(row.job_id, null); if (row.failures < 3) await step() }
  assert.equal((await step(true)).next, 'backup')
  await assert.rejects(step(false), /could not transcribe/)
  row = { job_id: 'job9', failures: 0, down_since: null }; answer = { status: 'done', progress: 1, result: { duration: 5, lines: [] } }
  assert.deepEqual(await step(), { next: 'save', result: answer.result, job: 'job9' })
})

const hit = (n, snippet) => ({ session_id: 's', segment_idx: n, snippet })
const db = { rpc: async (name) => ({ error: null, data: name === 'search_memory' ? [hit(1, 'word')] : [hit(1, 'word'), hit(2, 'meaning'), hit(3, 'noise')] }) }
const finder = (scores, enough_evidence) => ({ embed: async () => ['[]'], rank: async (_, p) => ({ min_score: 0, enough_evidence,
  results: p.map((text, index) => ({ index, score: scores[text] })).sort((a, b) => b.score - a.score) }) })
test('search adds lines close in meaning, drops noise, and still works when the PC is off', async () => {
  const r = await findLines(db, finder({ word: -5, meaning: 3, noise: -4 }, true), 'q', null, 10)
  assert.deepEqual(r.hits.map((h) => h.snippet), ['meaning', 'word']); assert.equal(r.strong, true)
  for (const ai of [null, { embed: async () => { throw new Unreachable('x') } }]) {
    const p = await findLines(db, ai, 'q', null, 10)
    assert.deepEqual(p.hits.map((h) => h.snippet), ['word']); assert.equal(p.strong, null)
  }
})
test('overview questions are recognised; out of AI, the exact words are shown', () => {
  for (const q of ['What did we decide recently?', 'What did I promise to do?', 'What is the next deadline?', 'إيه آخر القرارات اللي أخدناها؟', 'أنا وعدت أعمل إيه؟', 'إيه أقرب deadline؟'])
    assert.ok(isOverview(q), q)
  assert.ok(!isOverview('Who fixes the OTP screen?'))
  assert.equal(quotesOnly('budget?', sources).citations[0].quote, lines[0].text)
})
test('dates and language are given to the AI, and a date in the wrong year is corrected', () => {
  const ar = extractInput([{ idx: 0, text: 'هنبعت الـ proposal بكرة' }], '2026-12-30')
  assert.match(ar, /Wednesday 2026-12-30\. Next days: tomorrow, Thursday 2026-12-31/); assert.match(ar, /Egyptian Arabic/)
  assert.doesNotMatch(extractInput(lines.slice(0, 1), '2026-12-30'), /Egyptian/)
  const due = (due_date) => validateNotes({ tasks: [item(0, 'هتبعت العقد', { due_date })] }, [{ idx: 0, text: 'سارة هتبعت العقد الشهر ده' }], '2026-12-30').tasks[0].due_date
  assert.deepEqual(['2026-01-07', '2027-01-07', '2026-12-20', '2026-12-31'].map(due), ['2027-01-07', '2027-01-07', '2026-12-20', '2026-12-31'])
})
test('a deadline nobody said is dropped; the task stays', () => {
  const due = (text) => validateNotes({ tasks: [item(0, text, { due_date: '2027-01-05' })] }, [{ idx: 0, text }], '2026-12-30').tasks.map((t) => t.due_date)
  for (const t of ['I will send it on Tuesday', 'send it next week please', 'هبعته يوم التلات', 'finish it by the 5th', 'خلصه بكرة']) assert.deepEqual(due(t), ['2027-01-05'], t)
  for (const t of ['We only needed one computer', 'I think there were too many slides', 'we may use twelve buttons, next slide', 'هنغير لون الزرار']) assert.deepEqual(due(t), [null], t)
})
test('merging can only choose among checked items, never add or reword', () => {
  const n = (k) => ({ summary: k, decisions: [{ text: k + '1', segment_idx: 0 }, { text: k + '2', segment_idx: 1 }], follow_ups: [], tasks: [] })
  assert.match(mergeInput([n('a'), n('b')]), /3\. b1/)
  assert.deepEqual(keepChosen([n('a'), n('b')], { decisions: [1, 4, 99, 'new decision'] }).decisions.map((d) => d.text), ['a1', 'b2'])
  assert.equal(keepChosen([n('a'), n('b')], {}).decisions.length, 4)
})
test('a model that writes broken JSON or gets too much text is skipped, not fatal', async () => {
  for (const bad of [json({ error: { code: 'json_validate_failed' } }, 400), json({}, 413)]) {
    let n = 0
    assert.deepEqual(await chatJson('k', 's', 'u', 10, async () => (n++ ? reply('{"a":1}') : bad)), { a: 1 })
  }
  await assert.rejects(chatJson('k', 's', 'u', 10, async () => json({}, 413)), (e) => !(e instanceof RateLimited))
  await assert.rejects(chatJson('k', 's', 'u', 10, async () => json({}, 401)), /401/)
})
test('answers with numbers are checked against only the sources they cite', () => {
  assert.ok(needsCheck('It costs 4.3 euros')); assert.ok(needsCheck('٤٠ ألف')); assert.ok(!needsCheck('In Alexandria'))
  const two = [...sources, { ...sources[0], ref: 'S2', segment_idx: 5, text: 'other line' }]
  const c = checkInput('q', 'a', [{ session_id: 'a', segment_idx: 0 }], two)
  assert.match(c, /40,000 pounds/); assert.doesNotMatch(c, /other line/)
})
