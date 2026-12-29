import test from 'node:test'
import assert from 'node:assert/strict'
import { quoteMatches, groundedIdx } from '../../supabase/functions/_shared/grounding.ts'
import { chunk, validateNotes } from '../../supabase/functions/_shared/extract.ts'
import { validateAnswer } from '../../supabase/functions/_shared/answer.ts'
import { chatJson, transcribe, RateLimited, CHAT_MODELS, EGYPTIAN_HINT } from '../../supabase/functions/_shared/groq.ts'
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
  const reply = async (_, o) => { form = o.body; return json({ segments: [s(EGYPTIAN_HINT), s('تمام')] }) }
  assert.deepEqual((await transcribe('k', new Blob(['x']), 'a', undefined, reply)).segments.map((x) => x.text), ['تمام'])
  assert.equal(form.get('prompt'), EGYPTIAN_HINT); assert.equal(form.get('language'), 'ar')
  await transcribe('k', new Blob(['x']), 'a', 'auto', reply)
  assert.equal(form.get('prompt'), null); assert.equal(form.get('language'), null)
  await transcribe('k', new Blob(['x']), 'a', 'english', reply)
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
