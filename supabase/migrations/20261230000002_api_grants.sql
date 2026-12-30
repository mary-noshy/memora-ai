-- Supabase is ending automatic access to new tables, so state what the app and server need.
-- Grants only open the table; the row level security policies still decide which rows.
grant select, update, delete on public.workspaces to authenticated;
grant select on public.workspace_members, public.segments to authenticated;
grant select, insert on public.consents, public.audio_parts to authenticated;
grant select, insert, update, delete on public.sessions, public.tasks to authenticated;
grant select, update on public.suggestions to authenticated;
grant select, delete on public.chat_messages to authenticated;

grant select, insert, update, delete on
  public.workspaces, public.workspace_members, public.consents, public.sessions, public.audio_parts,
  public.segments, public.tasks, public.suggestions, public.chat_messages to service_role;
