-- Our own AI server: speaker labels, search by meaning, and long transcription jobs.
create extension if not exists vector with schema extensions;

alter table public.sessions
  add column progress real not null default 0 check (progress between 0 and 1), -- transcription, for the progress bar
  add column speaker_names jsonb not null default '{}' check (jsonb_typeof(speaker_names) = 'object'); -- {"1": "Sara"}
alter table public.segments
  add column speaker smallint, -- null when the transcript came from the backup service, which cannot tell voices apart
  add column embedding extensions.vector(384);
create index on public.segments (session_id) where embedding is null;

-- One row while the AI server works on a recording. Server only: no policies, so users see nothing.
create table public.speech_jobs (
  session_id uuid primary key references public.sessions on delete cascade,
  job_id text,
  failures integer not null default 0,
  down_since timestamptz -- first failed contact, cleared as soon as the server answers
);
alter table public.speech_jobs enable row level security;
revoke all on public.speech_jobs from anon, authenticated;
grant all on public.speech_jobs to service_role;

-- Phone recordings of an hour are often 30 to 50 MB. 50 MB is the most the free Supabase plan accepts.
update storage.buckets set file_size_limit = 50000000 where id = 'audio';

-- Lines closest in meaning. Security invoker: RLS still applies. No index on purpose: an exact scan
-- never misses a line, and one workspace holds few enough lines for it to stay fast.
create function public.match_segments(query_vector text, ws uuid default null, max_results integer default 20)
returns table (session_id uuid, workspace_id uuid, title text, started_at timestamptz,
               segment_idx integer, start_seconds numeric, snippet text, score real)
language sql stable set search_path = '' as $$
  select s.id, s.workspace_id, s.title, s.started_at, g.idx, g.start_seconds, g.text,
         (1 - (g.embedding operator(extensions.<=>) query_vector::extensions.vector))::real
  from public.segments g join public.sessions s on s.id = g.session_id
  where g.embedding is not null and (ws is null or g.workspace_id = ws)
  order by g.embedding operator(extensions.<=>) query_vector::extensions.vector
  limit least(greatest(max_results, 1), 50)
$$;

create function public.set_embeddings(ids uuid[], vectors text[]) returns void
language sql set search_path = '' as $$
  update public.segments g set embedding = x.v::extensions.vector
  from unnest(ids, vectors) as x(id, v) where g.id = x.id
$$;
revoke all on function public.match_segments(text, uuid, integer), public.set_embeddings(uuid[], text[]) from public, anon, authenticated;
grant execute on function public.match_segments(text, uuid, integer) to authenticated, service_role;
grant execute on function public.set_embeddings(uuid[], text[]) to service_role;

-- Takes one recording for processing, so two callers never work on it together. A function because the REST
-- layer re-applies an update's filters to the changed row, and would report that nothing was taken.
create function public.claim_session(session uuid, lease_seconds integer) returns setof public.sessions
language sql set search_path = '' as $$
  update public.sessions set status = 'transcribing', error = null,
    next_attempt_at = pg_catalog.now() + pg_catalog.make_interval(secs => lease_seconds)
  where id = session and status in ('queued', 'transcribing', 'summarizing')
    and (next_attempt_at is null or next_attempt_at <= pg_catalog.now())
  returning *
$$;
revoke all on function public.claim_session(uuid, integer) from public, anon, authenticated;
grant execute on function public.claim_session(uuid, integer) to service_role;
