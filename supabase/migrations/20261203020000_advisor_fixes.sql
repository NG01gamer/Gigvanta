-- Fixes for the Supabase database advisor (security and performance lints).
--
--   1. public.rls_auto_enable(): Supabase creates this SECURITY DEFINER
--      function on new projects (it is not part of our migrations). It was
--      callable through the API by anon and authenticated, so execute is
--      revoked from them. Guarded, because local databases may not have it.
--   2. public.is_blocked() and public.viewer_max_age() are also SECURITY
--      DEFINER and executable by authenticated on purpose: they only answer
--      about the caller. A comment on each function records why.
--   3. auth_rls_initplan: RLS policies that called auth.uid() directly
--      re-evaluated it for every row. Each one is recreated with identical
--      semantics (same command, roles, permissive/restrictive, USING and
--      WITH CHECK) but with (select auth.uid()), which Postgres evaluates once
--      per statement. The list was taken from pg_policies after all earlier
--      migrations had been applied.
--
-- The "unused index" advisor notices are left alone on purpose.
-- Every statement can run on a database that already has some of it.

-- -----------------------------------------------------------------------------
-- 1. rls_auto_enable (Supabase-provided, may be absent)
-- -----------------------------------------------------------------------------
do $$
declare
  fn regprocedure;
begin
  for fn in
    select p.oid::regprocedure
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname = 'rls_auto_enable'
  loop
    execute format('revoke execute on function %s from public, anon, authenticated', fn);
  end loop;
end
$$;

-- -----------------------------------------------------------------------------
-- 2. Intentional SECURITY DEFINER helpers
-- -----------------------------------------------------------------------------
comment on function public.is_blocked(uuid, uuid) is
  'SECURITY DEFINER on purpose (advisor warning acknowledged): RLS policies need '
  'to see blocks in both directions, which blocked_users RLS hides from the caller. '
  'A signed-in caller only gets an answer for pairs that include themselves; any '
  'other pair returns false. Not executable by anon.';

comment on function public.viewer_max_age() is
  'SECURITY DEFINER on purpose (advisor warning acknowledged): it reads the '
  'caller''s own birth year from private_details for the job age filter and '
  'returns only a number about the caller (auth.uid()). Not executable by anon.';

-- -----------------------------------------------------------------------------
-- 3. RLS policies: auth.uid() -> (select auth.uid())
-- -----------------------------------------------------------------------------

drop policy if exists applications_insert_worker on public.applications;
create policy applications_insert_worker on public.applications
  as permissive for insert to authenticated
  with check (((worker_id = (select auth.uid())) AND (status = 'pending'::text) AND (private.my_role() = 'worker'::text) AND private.job_open_for_viewer(job_id)));

drop policy if exists applications_select_parties on public.applications;
create policy applications_select_parties on public.applications
  as permissive for select to authenticated
  using (((worker_id = (select auth.uid())) OR private.is_job_employer(job_id)));

drop policy if exists applications_update_parties on public.applications;
create policy applications_update_parties on public.applications
  as permissive for update to authenticated
  using (((worker_id = (select auth.uid())) OR private.is_job_employer(job_id)))
  with check (((worker_id = (select auth.uid())) OR private.is_job_employer(job_id)));

drop policy if exists blocked_users_insert_own on public.blocked_users;
create policy blocked_users_insert_own on public.blocked_users
  as permissive for insert to authenticated
  with check ((blocker_id = (select auth.uid())));

drop policy if exists blocked_users_select_own on public.blocked_users;
create policy blocked_users_select_own on public.blocked_users
  as permissive for select to authenticated
  using ((blocker_id = (select auth.uid())));

drop policy if exists blocked_users_update_own on public.blocked_users;
create policy blocked_users_update_own on public.blocked_users
  as permissive for update to authenticated
  using ((blocker_id = (select auth.uid())))
  with check ((blocker_id = (select auth.uid())));

drop policy if exists conversations_insert_participant on public.conversations;
create policy conversations_insert_participant on public.conversations
  as permissive for insert to authenticated
  with check (((((select auth.uid()) = user_a) OR ((select auth.uid()) = user_b)) AND (NOT public.is_blocked(user_a, user_b))));

drop policy if exists conversations_select_participants on public.conversations;
create policy conversations_select_participants on public.conversations
  as permissive for select to authenticated
  using ((((select auth.uid()) = user_a) OR ((select auth.uid()) = user_b)));

drop policy if exists conversations_update_participants on public.conversations;
create policy conversations_update_participants on public.conversations
  as permissive for update to authenticated
  using ((((select auth.uid()) = user_a) OR ((select auth.uid()) = user_b)))
  with check ((((select auth.uid()) = user_a) OR ((select auth.uid()) = user_b)));

drop policy if exists jobs_insert_employer on public.jobs;
create policy jobs_insert_employer on public.jobs
  as permissive for insert to authenticated
  with check (((employer_id = (select auth.uid())) AND (private.my_role() = 'employer'::text)));

drop policy if exists jobs_update_own on public.jobs;
create policy jobs_update_own on public.jobs
  as permissive for update to authenticated
  using ((employer_id = (select auth.uid())))
  with check ((employer_id = (select auth.uid())));

drop policy if exists messages_insert_participant on public.messages;
create policy messages_insert_participant on public.messages
  as permissive for insert to authenticated
  with check (((sender_id = (select auth.uid())) AND private.is_conversation_participant(conversation_id) AND (NOT private.conversation_blocked(conversation_id))));

drop policy if exists notifications_select_own on public.notifications;
create policy notifications_select_own on public.notifications
  as permissive for select to authenticated
  using ((user_id = (select auth.uid())));

drop policy if exists notifications_update_own on public.notifications;
create policy notifications_update_own on public.notifications
  as permissive for update to authenticated
  using ((user_id = (select auth.uid())))
  with check ((user_id = (select auth.uid())));

drop policy if exists post_comments_insert_own on public.post_comments;
create policy post_comments_insert_own on public.post_comments
  as permissive for insert to authenticated
  with check (((author_id = (select auth.uid())) AND private.post_visible(post_id)));

drop policy if exists post_comments_update_own on public.post_comments;
create policy post_comments_update_own on public.post_comments
  as permissive for update to authenticated
  using ((author_id = (select auth.uid())))
  with check ((author_id = (select auth.uid())));

drop policy if exists post_likes_insert_own on public.post_likes;
create policy post_likes_insert_own on public.post_likes
  as permissive for insert to authenticated
  with check (((user_id = (select auth.uid())) AND private.post_visible(post_id)));

drop policy if exists post_likes_update_own on public.post_likes;
create policy post_likes_update_own on public.post_likes
  as permissive for update to authenticated
  using ((user_id = (select auth.uid())))
  with check ((user_id = (select auth.uid())));

drop policy if exists posts_insert_own on public.posts;
create policy posts_insert_own on public.posts
  as permissive for insert to authenticated
  with check ((author_id = (select auth.uid())));

drop policy if exists posts_update_own on public.posts;
create policy posts_update_own on public.posts
  as permissive for update to authenticated
  using ((author_id = (select auth.uid())))
  with check ((author_id = (select auth.uid())));

drop policy if exists private_details_insert_own on public.private_details;
create policy private_details_insert_own on public.private_details
  as permissive for insert to authenticated
  with check ((user_id = (select auth.uid())));

drop policy if exists private_details_select_own on public.private_details;
create policy private_details_select_own on public.private_details
  as permissive for select to authenticated
  using ((user_id = (select auth.uid())));

drop policy if exists private_details_update_own on public.private_details;
create policy private_details_update_own on public.private_details
  as permissive for update to authenticated
  using ((user_id = (select auth.uid())))
  with check ((user_id = (select auth.uid())));

drop policy if exists profiles_insert_own on public.profiles;
create policy profiles_insert_own on public.profiles
  as permissive for insert to authenticated
  with check ((id = (select auth.uid())));

drop policy if exists profiles_update_own on public.profiles;
create policy profiles_update_own on public.profiles
  as permissive for update to authenticated
  using ((id = (select auth.uid())))
  with check ((id = (select auth.uid())));

drop policy if exists reports_insert_own on public.reports;
create policy reports_insert_own on public.reports
  as permissive for insert to authenticated
  with check ((reporter_id = (select auth.uid())));

drop policy if exists reports_select_own on public.reports;
create policy reports_select_own on public.reports
  as permissive for select to authenticated
  using ((reporter_id = (select auth.uid())));

drop policy if exists saved_jobs_insert_own on public.saved_jobs;
create policy saved_jobs_insert_own on public.saved_jobs
  as permissive for insert to authenticated
  with check ((user_id = (select auth.uid())));

drop policy if exists saved_jobs_select_own on public.saved_jobs;
create policy saved_jobs_select_own on public.saved_jobs
  as permissive for select to authenticated
  using ((user_id = (select auth.uid())));

drop policy if exists saved_jobs_update_own on public.saved_jobs;
create policy saved_jobs_update_own on public.saved_jobs
  as permissive for update to authenticated
  using ((user_id = (select auth.uid())))
  with check ((user_id = (select auth.uid())));
