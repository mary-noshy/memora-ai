// Runs the real migrations in an in-process Postgres and attacks the access rules.
import { PGlite } from '@electric-sql/pglite'
import { pg_trgm } from '@electric-sql/pglite/contrib/pg_trgm'
import { vector } from '@electric-sql/pglite-pgvector'
import { readFileSync, readdirSync } from 'node:fs'
import test from 'node:test'
import assert from 'node:assert/strict'

const dir = new URL('../../supabase/migrations/', import.meta.url)
const A = '00000000-0000-0000-0000-00000000000a', B = '00000000-0000-0000-0000-00000000000b'
const db = new PGlite({ extensions: { pg_trgm, vector } })

// Minimal stand-ins for what Supabase provides.
await db.exec(`
  create role anon; create role authenticated; create role service_role bypassrls;
  create schema extensions; create schema auth; create schema storage;
  create table auth.users (id uuid primary key);
  create function auth.jwt() returns jsonb language sql stable as $$ select nullif(current_setting('request.jwt.claims', true), '')::jsonb $$;
  create function auth.uid() returns uuid language sql stable as $$ select (auth.jwt()->>'sub')::uuid $$;
  create table storage.buckets (id text primary key, name text, public boolean, file_size_limit bigint);
  create table storage.objects (id uuid default gen_random_uuid(), bucket_id text, name text);
  alter table storage.objects enable row level security;
  create function storage.foldername(n text) returns text[] language sql immutable as $$ select (string_to_array(n,'/'))[1:array_length(string_to_array(n,'/'),1)-1] $$;
  grant usage on schema public, auth, storage, extensions to anon, authenticated, service_role;
  alter default privileges in schema public grant all on tables to anon, authenticated, service_role;
  grant all on storage.objects to authenticated;
`)
for (const f of readdirSync(dir).sort()) await db.exec(readFileSync(new URL(f, dir), 'utf8'))
await db.exec(`insert into auth.users values ('${A}'), ('${B}')`)

const as = (user, sql, params = [], client) => db.transaction(async tx => {
  await tx.query(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify({ sub: user, ...(client && { client_id: client }) })])
  await tx.exec('set local role authenticated')
  return (await tx.query(sql, params)).rows
})
const wsOf = async (u, kind) => (await db.query('select id from workspaces where created_by=$1 and kind=$2', [u, kind])).rows[0].id
const aPersonal = await wsOf(A, 'personal'), aBusiness = await wsOf(A, 'business'), bPersonal = await wsOf(B, 'personal')

const addSession = async (user, ws, title, lines, keywords = '') => {
  const [s] = await as(user, `insert into sessions (workspace_id,title,source,participants_informed_at) values ($1,$2,'recording',now()) returning id`, [ws, title])
  await db.query(`update sessions set status='ready', summary=$2, keywords=$3 where id=$1`, [s.id, title, keywords])
  for (const [i, t] of lines.entries())
    await db.query('insert into segments (session_id,workspace_id,idx,start_seconds,end_seconds,text) values ($1,$2,$3,$4,$5,$6)', [s.id, ws, i, i * 5, i * 5 + 5, t])
  return s.id
}
const s1 = await addSession(A, aBusiness, 'Budget review', ['We agreed the marketing budget is 40,000 pounds.', 'Sara will send the contract on Sunday.'], 'budget ميزانية contract عقد')
const s2 = await addSession(A, aPersonal, 'مكالمة الدكتور', ['الميعاد الجديد للدكتور يوم الخميس الساعة ٧٣٠', 'لازم أجيب التحاليل معايا', 'هنبعت الـ proposal للـ client بكرة'])

test('signup creates one personal and one business workspace', async () => {
  assert.deepEqual((await as(A, 'select kind from workspaces order by kind')).map(r => r.kind), ['business', 'personal'])
})
test('another user sees nothing, in tables or search', async () => {
  for (const t of ['sessions', 'segments']) assert.equal((await as(B, `select * from ${t}`)).length, 0)
  assert.equal((await as(B, `select * from search_memory('budget')`)).length, 0)
  assert.equal((await as(B, `select * from search_memory('budget', $1)`, [aBusiness])).length, 0)
})
test('another user cannot write into my workspace or join it', async () => {
  await assert.rejects(as(B, `insert into tasks (workspace_id,title) values ($1,'x')`, [aBusiness]), /row-level security/)
  await assert.rejects(as(B, `insert into workspace_members values ($1,$2,'owner')`, [aBusiness, B]), /row-level security/)
  await assert.rejects(as(B, `insert into sessions (workspace_id,source,participants_informed_at) values ($1,'upload',now())`, [aBusiness]), /row-level security/)
})
test('a session needs the participants-informed confirmation', async () => {
  await assert.rejects(as(A, `insert into sessions (workspace_id,source) values ($1,'recording')`, [aPersonal]), /not-null/)
})
test('users cannot plant fake transcript lines', async () => {
  await assert.rejects(as(A, `insert into segments (session_id,workspace_id,idx,start_seconds,end_seconds,text) values ($1,$2,9,0,1,'fake')`, [s1, aBusiness]), /row-level security/)
})
test('rows cannot point at a session in a different workspace', async () => {
  await assert.rejects(as(A, `insert into tasks (workspace_id,session_id,title) values ($1,$2,'x')`, [aPersonal, s1]), /foreign key/)
})
test('an assistant token can read but never write', async () => {
  assert.equal((await as(A, 'select * from sessions', [], 'claude')).length, 2)
  await assert.rejects(as(A, `insert into tasks (workspace_id,title) values ($1,'x')`, [aBusiness], 'claude'), /row-level security/)
  assert.equal((await as(A, `update sessions set title='hacked' returning id`, [], 'claude')).length, 0)
  assert.equal((await as(A, 'delete from sessions returning id', [], 'claude')).length, 0)
  await assert.rejects(as(A, `insert into storage.objects (bucket_id,name) values ('audio',$1)`, [`${A}/x/0.m4a`], 'claude'), /row-level security/)
})
test('audio can only be uploaded to my own folder', async () => {
  await as(A, `insert into storage.objects (bucket_id,name) values ('audio',$1)`, [`${A}/${s1}/0.m4a`])
  await assert.rejects(as(B, `insert into storage.objects (bucket_id,name) values ('audio',$1)`, [`${A}/${s1}/1.m4a`]), /row-level security/)
  assert.equal((await as(B, 'select * from storage.objects')).length, 0)
})
test('search stays inside the chosen workspace', async () => {
  assert.equal((await as(A, `select * from search_memory('budget', $1)`, [aBusiness])).length, 1)
  assert.equal((await as(A, `select * from search_memory('budget', $1)`, [aPersonal])).length, 0)
})
test('Arabic search ignores the article and spelling variants', async () => {
  for (const q of ['دكتور', 'الدكتور', 'ميعاد', 'اجيب', '730'])
    assert.equal((await as(A, 'select * from search_memory($1)', [q]))[0]?.session_id, s2, q)
})
test('one search can mix Arabic and English', async () => {
  for (const q of ['proposal', 'هنبعت proposal', 'client بكره'])
    assert.match((await as(A, 'select * from search_memory($1)', [q]))[0]?.snippet ?? '', /proposal/, q)
})
test('an Arabic question finds an English meeting through its keywords', async () => {
  assert.equal((await as(A, `select * from search_summaries('الميزانية')`))[0]?.session_id, s1)
})
test('empty or hostile search text returns nothing instead of failing', async () => {
  for (const q of ['', '   ', `' | & ! :* \\`, 'the']) assert.equal((await as(A, 'select * from search_memory($1)', [q])).length, 0)
})

const vec = (...on) => JSON.stringify(Array.from({ length: 384 }, (_, i) => (on.includes(i) ? 1 : 0)))
test('search by meaning is ordered by closeness and never crosses users or workspaces', async () => {
  const { rows } = await db.query('select id, session_id, idx from segments')
  const id = (s, idx) => rows.find((r) => r.session_id === s && r.idx === idx).id
  await db.query('select set_embeddings($1, $2)', [[id(s1, 0), id(s1, 1), id(s2, 0)], [vec(1), vec(1, 2), vec(1)]])
  const find = (u, ws, client) => as(u, 'select * from match_segments($1, $2)', [vec(1), ws], client)
  assert.deepEqual((await find(A, aBusiness)).map((r) => r.segment_idx), [0, 1])
  assert.deepEqual((await find(A, aPersonal, 'claude')).map((r) => r.session_id), [s2])
  assert.equal((await find(A, null)).length, 3)
  assert.equal((await find(B, null)).length + (await find(B, aBusiness)).length, 0)
})
test('users cannot see transcription jobs or change search vectors', async () => {
  await db.query(`insert into speech_jobs (session_id, job_id) values ($1, 'secret')`, [s1])
  await assert.rejects(as(A, 'select * from speech_jobs'), /permission denied/)
  await assert.rejects(as(A, 'select set_embeddings($1, $2)', [[s1], [vec(1)]]), /permission denied/)
})
test('the owner can name speakers; another user and an assistant cannot', async () => {
  const name = (u, client) => as(u, `update sessions set speaker_names = '{"1":"Sara"}' where id = $1 returning id`, [s1], client)
  assert.equal((await name(B)).length, 0); assert.equal((await name(A, 'claude')).length, 0); assert.equal((await name(A)).length, 1)
})
test('a recording is taken once, and only by the server', async () => {
  await db.query(`update sessions set status = 'queued' where id = $1`, [s2])
  const take = async () => (await db.query('select * from claim_session($1, 170)', [s2])).rows
  assert.equal((await take())[0].status, 'transcribing'); assert.equal((await take()).length, 0)
  await assert.rejects(as(A, 'select * from claim_session($1, 170)', [s2]), /permission denied/)
})
