-- Admins: accounts the owner names in `public.admins` (in the SQL editor, see
-- supabase/README.md, "Admins"; or another admin names moderators below).
-- An admin is a moderator everywhere (private.is_moderator says yes for
-- them), and can also, from a signed-in account:
--   * edit another employer's job (admin_update_job) or delete it
--     (admin_delete_job),
--   * delete a Community post or comment (admin_delete_post,
--     admin_delete_comment),
--   * limit an account from messaging anyone under 18, or lift that limit
--     (admin_set_restricted, the same limit reports and moderators set),
--   * list, name and remove moderators (admin_list_moderators,
--     admin_add_moderator, admin_remove_moderator), and find accounts by
--     name (admin_find_users).
-- Every rule a client's save meets still holds: an edit goes through every
-- trigger on jobs (the youth hours, ended jobs, the schedule, pay once
-- someone is accepted, a raised minimum age, the hidden-job and repost
-- locks), and a delete only goes where the employer's own delete would.
-- Each action is written to the moderation log (`action` `admin`, the reason
-- as `note`) and the person it concerns is told (kind `moderation`, or
-- `account_restricted`; applicants of a deleted job get `job_removed`
-- naming a moderator). Nobody acts on their own job, post, comment or
-- account this way. Admins read nothing more than before: no messages, no
-- private details, ID documents only in the moderators' window.
--
-- Additive: one new table, a new log column and log action, new functions,
-- and three functions redefined from their newest bodies
-- (private.is_moderator, private.jobs_before_delete; the log's CHECK is
-- replaced by a wider one). The 1.x desktop apps use none of it.

-- -----------------------------------------------------------------------------
-- 1. Who is an admin, and the log
-- -----------------------------------------------------------------------------

create table if not exists public.admins (
  user_id    uuid primary key references public.profiles(id) on delete cascade,
  note       text check (char_length(note) <= 200),
  created_at timestamptz not null default now()
);

-- Row-level security on with no policies: only service_role (which bypasses
-- it) and the security-definer functions below reach these rows.
alter table public.admins enable row level security;
revoke all on public.admins from public, anon, authenticated;
grant all on public.admins to service_role;

-- `admin` rows: what an admin did (`decision`: edit, delete, restrict,
-- lift, add_moderator, remove_moderator). `details` says which fields an
-- edit changed ({"fields": [...]}).
alter table public.moderation_log add column if not exists details jsonb;
alter table public.moderation_log drop constraint if exists moderation_log_action_check;
alter table public.moderation_log add constraint moderation_log_action_check
  check (action in ('verification', 'report', 'view', 'admin'));

-- -----------------------------------------------------------------------------
-- 2. The checks
-- -----------------------------------------------------------------------------

create or replace function private.is_admin(p uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select p is not null and exists (select 1 from public.admins a where a.user_id = p);
$$;

-- As in 20261214000000_moderators.sql, and an admin is a moderator too.
create or replace function private.is_moderator(p uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select p is not null
     and (exists (select 1 from public.moderators m where m.user_id = p)
          or exists (select 1 from public.admins a where a.user_id = p));
$$;

-- The caller, when they are an admin; anyone else gets 403 not_admin.
create or replace function private.admin_caller()
returns uuid
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_me uuid := auth.uid();
begin
  if not private.is_admin(v_me) then
    raise exception 'only Gigvanta admins can do this' using errcode = '42501', hint = 'not_admin';
  end if;
  return v_me;
end;
$$;

-- An admin's reason, optional: white space and line breaks folded to single
-- spaces, null when empty, at most 200 characters (so a notification with
-- the job's title and the reason always fits).
create or replace function private.admin_reason(p_reason text)
returns text
language plpgsql immutable
set search_path = ''
as $$
declare
  v text := nullif(btrim(regexp_replace(coalesce(p_reason, ''), '\s+', ' ', 'g')), '');
begin
  if char_length(v) > 200 then
    raise exception 'the reason is too long (at most 200 characters)' using errcode = '22001', hint = 'reason_long';
  end if;
  return v;
end;
$$;

-- " Reason: <reason>" at the end of a notification, or nothing.
create or replace function private.admin_reason_text(p_reason text)
returns text
language sql immutable
set search_path = ''
as $$
  select coalesce(' Reason: ' || p_reason, '');
$$;

create or replace function private.admin_log(p_me uuid, p_kind text, p_target uuid, p_decision text, p_note text,
                                             p_details jsonb default null)
returns void
language sql volatile security definer
set search_path = ''
as $$
  insert into public.moderation_log (moderator_id, action, target_kind, target_id, decision, note, details)
  values (p_me, 'admin', p_kind, p_target, p_decision, p_note, p_details);
$$;

-- "<the start of a post or comment>": spaces folded, at most 80 characters.
create or replace function private.admin_excerpt(p_text text)
returns text
language sql stable
set search_path = ''
as $$
  select private.elide(btrim(regexp_replace(coalesce(p_text, ''), '\s+', ' ', 'g')), 80);
$$;

-- -----------------------------------------------------------------------------
-- 3. Jobs
-- -----------------------------------------------------------------------------

-- As in 20261204000000_qa_fixes.sql; a job a moderator deletes
-- (admin_delete_job sets gigvanta.removed_by_moderator) says so.
create or replace function private.jobs_before_delete()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_mod boolean := coalesce(current_setting('gigvanta.removed_by_moderator', true), '') = 'on';
begin
  perform private.notify(a.worker_id, 'job_removed',
                         case when v_mod then 'Job removed by a moderator' else 'Job removed' end,
                         format(case when v_mod
                                     then '"%s" was removed by a Gigvanta moderator, so your application was closed.'
                                     else '"%s" was removed by the employer, so your application was closed.' end,
                                old.title),
                         null)
     from public.applications a
    where a.job_id = old.id and a.status in ('pending', 'accepted');

  update public.conversations c set job_id = null
   where c.job_id = old.id
     and not exists (select 1 from public.conversations o
                      where o.user_a = c.user_a and o.user_b = c.user_b and o.job_id is null);
  return old;
end;
$$;

-- Edits another employer's published job: p_patch holds the fields to change,
-- the ones an employer's own save writes (an object; any other key, or a
-- status other than open or closed, is 400 bad_patch). Only the fields whose
-- value changes are written, as one UPDATE through every trigger on jobs, so
-- each rule holds as for the employer: youth_hours, youth_hours_started,
-- job_ended, bad_schedule, the pay once someone is accepted, a raised
-- minimum age closing applications, job_hidden_locked and repost. Returns the
-- job as saved. An edit that changes nothing returns the job and tells
-- nobody; otherwise the employer is told (with the reason, if any) and the
-- log gets the fields changed. Refused: own_case (the caller's own job),
-- draft_job (a draft is its employer's), 404 not_found.
create or replace function public.admin_update_job(p_job uuid, p_patch jsonb, p_reason text default null)
returns jsonb
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  c_fields constant text[] := array['title', 'description', 'category', 'location', 'payment_type', 'payment',
    'duration', 'duration_kind', 'experience_level', 'remote', 'skills', 'min_age', 'schedule_kind', 'start_date',
    'end_date', 'weekdays', 'start_time', 'end_time', 'status'];
  v_me      uuid := private.admin_caller();
  v_reason  text := private.admin_reason(p_reason);
  v_keys    text[];
  v_changed text[];
  v_old     public.jobs;
  v_new     public.jobs;
begin
  if p_patch is null or jsonb_typeof(p_patch) <> 'object' or p_patch = '{}'::jsonb then
    raise exception 'the changes must be an object of job fields' using errcode = '22023', hint = 'bad_patch';
  end if;
  select array_agg(k order by k) into v_keys from jsonb_object_keys(p_patch) k;
  if not v_keys <@ c_fields then
    raise exception 'only these fields can be changed: %', array_to_string(c_fields, ', ')
      using errcode = '22023', hint = 'bad_patch';
  end if;
  if p_patch ? 'status' and coalesce(p_patch ->> 'status', '') not in ('open', 'closed') then
    raise exception 'the status can only be open or closed' using errcode = '22023', hint = 'bad_patch';
  end if;

  select * into v_old from public.jobs j where j.id = p_job for update;
  if not found then
    raise exception 'there is no such job' using errcode = 'PT404', hint = 'not_found';
  end if;
  if v_old.employer_id = v_me then
    raise exception 'admins edit their own jobs in My jobs' using errcode = '42501', hint = 'own_case';
  end if;
  if v_old.status = 'draft' then
    raise exception 'a draft is its employer''s until it is published' using errcode = '42501', hint = 'draft_job';
  end if;

  v_new := jsonb_populate_record(v_old, p_patch);
  select coalesce(array_agg(k order by k), '{}') into v_changed
    from unnest(v_keys) k
   where to_jsonb(v_new) -> k is distinct from to_jsonb(v_old) -> k;
  if cardinality(v_changed) = 0 then
    return to_jsonb(v_old);
  end if;

  execute format('update public.jobs j set %s from jsonb_populate_record(null::public.jobs, $1) r '
                 'where j.id = $2 returning j.*',
                 (select string_agg(format('%I = r.%I', k, k), ', ') from unnest(v_changed) k))
     using p_patch, p_job
      into v_new;

  perform private.notify(v_new.employer_id, 'moderation', 'Job edited by a moderator',
                         format('A Gigvanta moderator edited your job "%s".', v_new.title)
                           || private.admin_reason_text(v_reason),
                         v_new.id);
  perform private.admin_log(v_me, 'job', v_new.id, 'edit', v_reason,
                            jsonb_build_object('fields', to_jsonb(v_changed)));
  return to_jsonb(v_new);
end;
$$;

-- Deletes another employer's job where the employer's own delete would
-- (private.job_deletable): not while work on it is under way or done, nor
-- with reviews (403 work_under_way; close it instead), nor while it is
-- hidden after reports (403 job_hidden_locked, from jobs_hidden_lock). Its
-- pending and accepted applicants are told a moderator removed it
-- (jobs_before_delete), its employer too, with the reason if any.
create or replace function public.admin_delete_job(p_job uuid, p_reason text default null)
returns void
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me     uuid := private.admin_caller();
  v_reason text := private.admin_reason(p_reason);
  v_job    public.jobs;
begin
  select * into v_job from public.jobs j where j.id = p_job for update;
  if not found then
    raise exception 'there is no such job' using errcode = 'PT404', hint = 'not_found';
  end if;
  if v_job.employer_id = v_me then
    raise exception 'admins delete their own jobs in My jobs' using errcode = '42501', hint = 'own_case';
  end if;
  -- Wait for an application step still being saved, and hold the
  -- applications until this is saved, so the check reads them as they are.
  perform private.lock_job_applications(p_job);
  if exists (select 1 from public.applications a where a.job_id = p_job and a.status in ('in_progress', 'completed'))
     or exists (select 1 from public.reviews r where r.job_id = p_job) then
    raise exception 'work on this job is under way or done, so it can''t be deleted; close it instead'
      using errcode = '42501', hint = 'work_under_way';
  end if;

  perform set_config('gigvanta.removed_by_moderator', 'on', true);
  delete from public.jobs j where j.id = p_job;
  perform set_config('gigvanta.removed_by_moderator', '', true);

  perform private.notify(v_job.employer_id, 'moderation', 'Job removed by a moderator',
                         format('A Gigvanta moderator removed your job "%s".', v_job.title)
                           || private.admin_reason_text(v_reason),
                         null);
  perform private.admin_log(v_me, 'job', p_job, 'delete', v_reason);
end;
$$;

-- -----------------------------------------------------------------------------
-- 4. Posts and comments
-- -----------------------------------------------------------------------------

-- Deletes a post as its author would (the text becomes "[deleted]", for
-- good); the author is told, with its start and the reason if any. A post
-- hidden after reports can be deleted too (its reported text stays with the
-- reports). 404 not_found when it is missing or deleted already.
create or replace function public.admin_delete_post(p_post uuid, p_reason text default null)
returns void
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me     uuid := private.admin_caller();
  v_reason text := private.admin_reason(p_reason);
  v_post   public.posts;
begin
  select * into v_post from public.posts p where p.id = p_post for update;
  if not found or v_post.deleted then
    raise exception 'there is no such post' using errcode = 'PT404', hint = 'not_found';
  end if;
  if v_post.author_id = v_me then
    raise exception 'admins delete their own posts on the Community page' using errcode = '42501', hint = 'own_case';
  end if;
  update public.posts p set deleted = true where p.id = p_post;
  perform private.notify(v_post.author_id, 'moderation', 'Post removed by a moderator',
                         format('A Gigvanta moderator removed your post "%s".', private.admin_excerpt(v_post.body))
                           || private.admin_reason_text(v_reason),
                         null);
  perform private.admin_log(v_me, 'post', p_post, 'delete', v_reason);
end;
$$;

-- The same for a comment; the notification links to its post.
create or replace function public.admin_delete_comment(p_comment uuid, p_reason text default null)
returns void
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me      uuid := private.admin_caller();
  v_reason  text := private.admin_reason(p_reason);
  v_comment public.post_comments;
begin
  select * into v_comment from public.post_comments c where c.id = p_comment for update;
  if not found or v_comment.deleted then
    raise exception 'there is no such comment' using errcode = 'PT404', hint = 'not_found';
  end if;
  if v_comment.author_id = v_me then
    raise exception 'admins delete their own comments on the Community page' using errcode = '42501', hint = 'own_case';
  end if;
  update public.post_comments c set deleted = true where c.id = p_comment;
  perform private.notify(v_comment.author_id, 'moderation', 'Comment removed by a moderator',
                         format('A Gigvanta moderator removed your comment "%s".', private.admin_excerpt(v_comment.body))
                           || private.admin_reason_text(v_reason),
                         v_comment.post_id);
  perform private.admin_log(v_me, 'comment', p_comment, 'delete', v_reason);
end;
$$;

-- -----------------------------------------------------------------------------
-- 5. Accounts
-- -----------------------------------------------------------------------------

-- Limits an account from messaging anyone under 18 (p_on true), with the
-- restriction reports and moderators set (private.account_restrictions,
-- reason 'moderator'), or lifts it (false). Returns whether it is limited
-- now. Limiting tells the account, with the reason if any; lifting tells
-- nobody, as a moderator's restore doesn't, and leaves open reports about
-- the account in the queue. Asking for what already is changes nothing.
-- own_case for the caller's own account, 404 not_found, 400 without p_on.
create or replace function public.admin_set_restricted(p_user uuid, p_on boolean, p_reason text default null)
returns boolean
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me     uuid := private.admin_caller();
  v_reason text := private.admin_reason(p_reason);
begin
  if p_on is null then
    raise exception 'p_on must be true (limit) or false (lift the limit)' using errcode = '22023';
  end if;
  if p_user = v_me then
    raise exception 'admins can''t limit or lift their own account' using errcode = '42501', hint = 'own_case';
  end if;
  if not exists (select 1 from public.profiles pr where pr.id = p_user) then
    raise exception 'there is no such account' using errcode = 'PT404', hint = 'not_found';
  end if;
  -- One change at a time per account, so nobody is told twice.
  perform pg_advisory_xact_lock(hashtext('gigvanta.restriction'), hashtext(p_user::text));

  if p_on then
    if private.is_restricted(p_user) then
      return true;
    end if;
    insert into private.account_restrictions (user_id, reason) values (p_user, 'moderator')
    on conflict (user_id) do update set reason = excluded.reason, created_at = now(), lifted_at = null, note = null;
    perform private.notify(p_user, 'account_restricted', 'Messaging limited',
                           'A Gigvanta moderator limited your account, so you can''t message anyone under 18 for now.'
                             || private.admin_reason_text(v_reason),
                           null);
    perform private.admin_log(v_me, 'user', p_user, 'restrict', v_reason);
    return true;
  end if;

  update private.account_restrictions r set lifted_at = now(), note = v_reason
   where r.user_id = p_user and r.lifted_at is null;
  if found then
    perform private.admin_log(v_me, 'user', p_user, 'lift', v_reason);
  end if;
  return false;
end;
$$;

-- Everyone who moderates: admins first, then moderators, longest first.
-- [{user_id, display_name, role, is_admin, note, created_at}].
create or replace function public.admin_list_moderators()
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
begin
  perform private.admin_caller();
  return coalesce((
    select jsonb_agg(jsonb_build_object('user_id', x.user_id, 'display_name', p.display_name, 'role', p.role,
                                        'is_admin', x.is_admin, 'note', x.note, 'created_at', x.created_at)
                     order by x.is_admin desc, x.created_at, x.user_id)
      from (select a.user_id, true as is_admin, a.note, a.created_at from public.admins a
            union all
            select m.user_id, false, m.note, m.created_at from public.moderators m
             where not exists (select 1 from public.admins a where a.user_id = m.user_id)) x
      join public.profiles p on p.id = x.user_id), '[]'::jsonb);
end;
$$;

-- Names a moderator: 'added', 'already' (one already), or 'admin' (an admin
-- moderates already; nothing changes). 403 moderator_minor for someone
-- whose year of birth says under 18 (moderators see ID documents and
-- reported content), 404 not_found.
create or replace function public.admin_add_moderator(p_user uuid)
returns text
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me uuid := private.admin_caller();
begin
  if not exists (select 1 from public.profiles pr where pr.id = p_user) then
    raise exception 'there is no such account' using errcode = 'PT404', hint = 'not_found';
  end if;
  if private.is_admin(p_user) then
    return 'admin';
  end if;
  if private.is_minor(p_user) then
    raise exception 'moderators must be 18 or over' using errcode = '42501', hint = 'moderator_minor';
  end if;
  insert into public.moderators (user_id) values (p_user) on conflict (user_id) do nothing;
  if not found then
    return 'already';
  end if;
  perform private.admin_log(v_me, 'user', p_user, 'add_moderator', null);
  return 'added';
end;
$$;

-- Removes a moderator: 'removed' or 'not_moderator'. An admin is never
-- removed this way (403 is_admin): the owner does that in the SQL editor.
create or replace function public.admin_remove_moderator(p_user uuid)
returns text
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me uuid := private.admin_caller();
begin
  if private.is_admin(p_user) then
    raise exception 'admins are removed by the owner in the database' using errcode = '42501', hint = 'is_admin';
  end if;
  delete from public.moderators m where m.user_id = p_user;
  if not found then
    return 'not_moderator';
  end if;
  perform private.admin_log(v_me, 'user', p_user, 'remove_moderator', null);
  return 'removed';
end;
$$;

-- Accounts by the name everyone sees (display_name: for a private profile
-- "Jana N."), ignoring case and accents, or by their id: at most 20, the
-- same name first, then names that start with it. Only what any signed-in
-- account can read about a profile plus the account's standing:
-- [{id, display_name, role, created_at, is_moderator (named in moderators),
-- is_admin, restricted (can't message under-18s now)}]. Never an email, a
-- year of birth or other private details. 400 query_short under 2
-- characters.
create or replace function public.admin_find_users(p_query text)
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_q    text := btrim(coalesce(p_query, ''));
  v_id   uuid;
  v_fold text;
  v_like text;
begin
  perform private.admin_caller();
  if v_q ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    v_id := v_q::uuid;
  elsif char_length(v_q) < 2 then
    raise exception 'type at least 2 characters' using errcode = '22023', hint = 'query_short';
  end if;
  v_fold := private.fold(v_q);
  v_like := replace(replace(replace(v_fold, '\', '\\'), '%', '\%'), '_', '\_');
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', s.id, 'display_name', s.display_name, 'role', s.role, 'created_at', s.created_at,
             'is_moderator', exists (select 1 from public.moderators m where m.user_id = s.id),
             'is_admin', exists (select 1 from public.admins a where a.user_id = s.id),
             'restricted', private.is_restricted(s.id))
           order by s.rank, s.name, s.id)
      from (select pr.id, pr.display_name, pr.role, pr.created_at, private.fold(pr.display_name) as name,
                   case when v_id is not null or private.fold(pr.display_name) = v_fold then 0
                        when private.fold(pr.display_name) like v_like || '%' escape '\' then 1
                        else 2 end as rank
              from public.profiles pr
             where case when v_id is not null then pr.id = v_id
                        else private.fold(pr.display_name) like '%' || v_like || '%' escape '\' end
             order by rank, name, pr.id
             limit 20) s), '[]'::jsonb);
end;
$$;

-- Whether the caller is an admin (the website shows the admin tools).
create or replace function public.am_i_admin()
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select private.is_admin(auth.uid());
$$;

-- -----------------------------------------------------------------------------
-- 6. Grants, written out (default privileges only cover the role that set them)
-- -----------------------------------------------------------------------------

revoke all on function private.is_admin(uuid), private.admin_caller(), private.admin_reason(text),
  private.admin_reason_text(text), private.admin_log(uuid, text, uuid, text, text, jsonb),
  private.admin_excerpt(text) from public, anon, authenticated;
revoke all on function private.jobs_before_delete() from public, anon, authenticated;
-- (private.is_moderator keeps its grant to authenticated: Storage policies call it.)

revoke all on function public.am_i_admin(), public.admin_update_job(uuid, jsonb, text),
  public.admin_delete_job(uuid, text), public.admin_delete_post(uuid, text), public.admin_delete_comment(uuid, text),
  public.admin_set_restricted(uuid, boolean, text), public.admin_list_moderators(), public.admin_add_moderator(uuid),
  public.admin_remove_moderator(uuid), public.admin_find_users(text) from public, anon, authenticated;
grant execute on function public.am_i_admin(), public.admin_update_job(uuid, jsonb, text),
  public.admin_delete_job(uuid, text), public.admin_delete_post(uuid, text), public.admin_delete_comment(uuid, text),
  public.admin_set_restricted(uuid, boolean, text), public.admin_list_moderators(), public.admin_add_moderator(uuid),
  public.admin_remove_moderator(uuid), public.admin_find_users(text) to authenticated;

notify pgrst, 'reload schema';
