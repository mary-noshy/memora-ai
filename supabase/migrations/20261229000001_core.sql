-- MEMORA AI core schema. Every row belongs to a workspace; RLS is the access boundary.
create extension if not exists pg_trgm with schema extensions;
create schema if not exists private;
grant usage on schema private to authenticated;

-- ---------- text normalisation (Arabic + English lexical search) ----------
create function public.norm_text(t text) returns text
language sql immutable parallel safe set search_path = '' as $$
  select pg_catalog.regexp_replace(
    pg_catalog.translate(
      pg_catalog.regexp_replace(pg_catalog.lower(coalesce(t, '')), '[ًٌٍَُِّْـ]', '', 'g'),
      'أإآىة٠١٢٣٤٥٦٧٨٩', 'ااايه0123456789'),
    '(^|\s)[وفبك]?(ال|لل)', '\1', 'g')
$$;

-- ---------- tables ----------
create table public.workspaces (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(name) between 1 and 80),
  kind text not null check (kind in ('personal', 'business')),
  created_by uuid not null references auth.users on delete cascade,
  created_at timestamptz not null default now()
);

create table public.workspace_members (
  workspace_id uuid not null references public.workspaces on delete cascade,
  user_id uuid not null references auth.users on delete cascade,
  role text not null default 'member' check (role in ('owner', 'member')),
  primary key (workspace_id, user_id)
);
create index on public.workspace_members (user_id);

create table public.consents (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  kind text not null check (kind in ('terms', 'privacy', 'recording', 'ai_processing')),
  version text not null,
  granted boolean not null,
  created_at timestamptz not null default now()
);
create index on public.consents (user_id, kind, created_at desc);

create table public.sessions (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces on delete cascade,
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  title text not null default 'New memory',
  source text not null check (source in ('recording', 'upload')),
  started_at timestamptz not null default now(),
  duration_seconds integer not null default 0 check (duration_seconds >= 0),
  language text,
  -- 'mixed' is Arabic and English in one conversation, the normal case for our users.
  spoken text not null default 'mixed' check (spoken in ('mixed', 'english', 'auto')),
  status text not null default 'uploading'
    check (status in ('uploading', 'queued', 'transcribing', 'summarizing', 'ready', 'failed')),
  error text,
  attempts integer not null default 0,
  next_attempt_at timestamptz,
  -- The person recording confirms that participants were informed. No confirmation, no session.
  participants_informed_at timestamptz not null,
  keep_audio boolean not null default false,
  audio_deleted_at timestamptz,
  summary text,
  decisions jsonb not null default '[]',   -- [{text, segment_idx}]
  follow_ups jsonb not null default '[]',  -- [{text, segment_idx}]
  -- Bilingual topics written at ingestion so Arabic queries can find English talk and vice versa.
  keywords text not null default '',
  -- Notes from transcript chunks already read, so a rate-limited run resumes instead of restarting.
  chunk_notes jsonb not null default '[]',
  created_at timestamptz not null default now(),
  fts tsvector generated always as (
    setweight(to_tsvector('english'::regconfig, public.norm_text(title)), 'A') ||
    setweight(to_tsvector('english'::regconfig, public.norm_text(keywords)), 'B') ||
    setweight(to_tsvector('english'::regconfig, public.norm_text(summary)), 'B')
  ) stored,
  unique (id, workspace_id)
);
create index on public.sessions (workspace_id, started_at desc);
create index on public.sessions using gin (fts);
create index on public.sessions (next_attempt_at) where status in ('queued', 'transcribing', 'summarizing');

-- Long recordings are uploaded as several parts, each under the 25 MB transcription limit.
create table public.audio_parts (
  session_id uuid not null,
  workspace_id uuid not null,
  idx integer not null check (idx >= 0),
  path text not null unique,
  offset_seconds numeric not null default 0,
  transcribed_at timestamptz,
  primary key (session_id, idx),
  foreign key (session_id, workspace_id) references public.sessions (id, workspace_id) on delete cascade
);

create table public.segments (
  id uuid primary key default gen_random_uuid(),
  session_id uuid not null,
  workspace_id uuid not null,
  idx integer not null,
  start_seconds numeric not null,
  end_seconds numeric not null,
  text text not null,
  fts tsvector generated always as (to_tsvector('english'::regconfig, public.norm_text(text))) stored,
  unique (session_id, idx),
  -- Composite key: a segment can never point at a session in another workspace.
  foreign key (session_id, workspace_id) references public.sessions (id, workspace_id) on delete cascade
);
create index on public.segments using gin (fts);
create index on public.segments (workspace_id);

create table public.tasks (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces on delete cascade,
  session_id uuid,
  title text not null check (char_length(title) between 1 and 500),
  kind text not null default 'task' check (kind in ('task', 'commitment')),
  owner_name text,
  due_date date,
  done boolean not null default false,
  source_segment_idx integer,
  created_at timestamptz not null default now(),
  foreign key (session_id, workspace_id) references public.sessions (id, workspace_id) on delete cascade
);
create index on public.tasks (workspace_id, done, due_date);

create table public.suggestions (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null,
  session_id uuid not null,
  text text not null,
  reason text not null,
  source_segment_idx integer,
  dismissed boolean not null default false,
  created_at timestamptz not null default now(),
  foreign key (session_id, workspace_id) references public.sessions (id, workspace_id) on delete cascade
);
create index on public.suggestions (workspace_id, dismissed, created_at desc);

create table public.chat_messages (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces on delete cascade,
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  role text not null check (role in ('user', 'assistant')),
  content text not null,
  citations jsonb not null default '[]',  -- [{session_id, segment_idx, quote}]
  created_at timestamptz not null default now()
);
create index on public.chat_messages (workspace_id, user_id, created_at);

-- ---------- access helpers ----------
create function private.is_member(ws uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.workspace_members m
                 where m.workspace_id = ws and m.user_id = (select auth.uid()))
$$;

-- OAuth access tokens (Claude and other MCP clients) carry client_id; app logins do not.
create function private.is_app_login() returns boolean
language sql stable set search_path = '' as $$
  select (auth.jwt() ->> 'client_id') is null
$$;
revoke all on function private.is_member(uuid), private.is_app_login() from public;
grant execute on function private.is_member(uuid), private.is_app_login() to authenticated;

-- ---------- row level security ----------
do $$
declare t text;
begin
  foreach t in array array['workspaces','workspace_members','consents','sessions','audio_parts',
                           'segments','tasks','suggestions','chat_messages'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon', t);
    -- Restrictive: ANDed with every other policy, so assistants stay read-only whatever is added later.
    execute format('create policy assistant_no_insert on public.%I as restrictive for insert to authenticated with check (private.is_app_login())', t);
    execute format('create policy assistant_no_update on public.%I as restrictive for update to authenticated using (private.is_app_login())', t);
    execute format('create policy assistant_no_delete on public.%I as restrictive for delete to authenticated using (private.is_app_login())', t);
  end loop;
end $$;

create policy read on public.workspaces for select to authenticated using (private.is_member(id));
create policy rename on public.workspaces for update to authenticated
  using (created_by = (select auth.uid())) with check (created_by = (select auth.uid()));
create policy remove on public.workspaces for delete to authenticated using (created_by = (select auth.uid()));

create policy read on public.workspace_members for select to authenticated using (private.is_member(workspace_id));

create policy read on public.consents for select to authenticated using (user_id = (select auth.uid()));
create policy add on public.consents for insert to authenticated with check (user_id = (select auth.uid()));

create policy read on public.sessions for select to authenticated using (private.is_member(workspace_id));
create policy add on public.sessions for insert to authenticated
  with check (user_id = (select auth.uid()) and private.is_member(workspace_id));
create policy edit on public.sessions for update to authenticated
  using (user_id = (select auth.uid()) and private.is_member(workspace_id))
  with check (user_id = (select auth.uid()) and private.is_member(workspace_id));
create policy remove on public.sessions for delete to authenticated using (user_id = (select auth.uid()));

create policy read on public.audio_parts for select to authenticated using (private.is_member(workspace_id));
create policy add on public.audio_parts for insert to authenticated with check (
  private.is_member(workspace_id)
  and split_part(path, '/', 1) = (select auth.uid())::text
  and split_part(path, '/', 2) = session_id::text);

-- Transcripts are written only by the server, so nobody can plant a fake memory.
create policy read on public.segments for select to authenticated using (private.is_member(workspace_id));

create policy read on public.tasks for select to authenticated using (private.is_member(workspace_id));
create policy add on public.tasks for insert to authenticated with check (private.is_member(workspace_id));
create policy edit on public.tasks for update to authenticated
  using (private.is_member(workspace_id)) with check (private.is_member(workspace_id));
create policy remove on public.tasks for delete to authenticated using (private.is_member(workspace_id));

create policy read on public.suggestions for select to authenticated using (private.is_member(workspace_id));
create policy edit on public.suggestions for update to authenticated
  using (private.is_member(workspace_id)) with check (private.is_member(workspace_id));

create policy read on public.chat_messages for select to authenticated
  using (user_id = (select auth.uid()) and private.is_member(workspace_id));
create policy remove on public.chat_messages for delete to authenticated using (user_id = (select auth.uid()));

-- ---------- new accounts get separate personal and business workspaces ----------
create function private.on_new_user() returns trigger
language plpgsql security definer set search_path = '' as $$
declare ws uuid; k text;
begin
  foreach k in array array['personal', 'business'] loop
    insert into public.workspaces (name, kind, created_by) values (initcap(k), k, new.id) returning id into ws;
    insert into public.workspace_members values (ws, new.id, 'owner');
  end loop;
  return new;
end $$;
create trigger on_new_user after insert on auth.users for each row execute function private.on_new_user();

-- ---------- private audio bucket ----------
insert into storage.buckets (id, name, public, file_size_limit)
values ('audio', 'audio', false, 25000000) on conflict (id) do nothing;

create policy audio_add on storage.objects for insert to authenticated with check (
  bucket_id = 'audio' and (storage.foldername(name))[1] = (select auth.uid())::text and private.is_app_login());
create policy audio_read on storage.objects for select to authenticated using (
  bucket_id = 'audio' and (storage.foldername(name))[1] = (select auth.uid())::text and private.is_app_login());
create policy audio_remove on storage.objects for delete to authenticated using (
  bucket_id = 'audio' and (storage.foldername(name))[1] = (select auth.uid())::text and private.is_app_login());

-- ---------- search (security invoker: RLS still applies to the caller) ----------
create function public.any_word_query(q text) returns tsquery
language sql immutable set search_path = '' as $$
  select coalesce(string_agg(pg_catalog.quote_literal(lexeme), ' | '), '')::tsquery
  from unnest(to_tsvector('english'::regconfig, public.norm_text(q)))
$$;

create function public.search_memory(q text, ws uuid default null, max_results integer default 20)
returns table (session_id uuid, workspace_id uuid, title text, started_at timestamptz,
               segment_idx integer, start_seconds numeric, snippet text, score real)
language sql stable set search_path = '' as $$
  with query as (select public.any_word_query(q) as tsq)
  select s.id, s.workspace_id, s.title, s.started_at, g.idx, g.start_seconds, g.text,
         (ts_rank_cd(g.fts, query.tsq) + 0.3 * ts_rank_cd(s.fts, query.tsq))::real as score
  from query, public.segments g join public.sessions s on s.id = g.session_id
  where g.fts @@ query.tsq and (ws is null or g.workspace_id = ws)
  order by score desc, s.started_at desc
  limit least(greatest(max_results, 1), 50)
$$;

create function public.search_summaries(q text, ws uuid default null, max_results integer default 10)
returns table (session_id uuid, workspace_id uuid, title text, started_at timestamptz,
               summary text, decisions jsonb, follow_ups jsonb, score real)
language sql stable set search_path = '' as $$
  with query as (select public.any_word_query(q) as tsq)
  select s.id, s.workspace_id, s.title, s.started_at, s.summary, s.decisions, s.follow_ups,
         ts_rank_cd(s.fts, query.tsq)::real as score
  from query, public.sessions s
  where s.fts @@ query.tsq and s.status = 'ready' and (ws is null or s.workspace_id = ws)
  order by score desc, s.started_at desc
  limit least(greatest(max_results, 1), 50)
$$;
revoke all on function public.search_memory(text, uuid, integer), public.search_summaries(text, uuid, integer) from public, anon;
grant execute on function public.search_memory(text, uuid, integer), public.search_summaries(text, uuid, integer) to authenticated, service_role;
