-- =============================================================================
-- Gigvanta: safety rules for young users, closing the gaps found in review
-- (builds on 20261211000000_youth_safety.sql, which is left untouched)
--
--   1. Nobody becomes "under 18" just to contact young people. A client may
--      still correct its birth year to a later one (stricter for itself), but
--      for writing to someone under 18 an account counts as under 18 only if
--      it is a worker AND every birth year it has given says so (the oldest
--      one counts, kept in private.birth_year_floor). Employers always count
--      as adults here.
--   2. conversations.minor_adult follows age changes: recomputed whenever a
--      conversation changes (each message touches it, so a birthday on
--      1 January shows by the next message) and whenever a birth year
--      changes. An adult who claims to be younger still gets the flag.
--   3. Rate limits are counted one request at a time per account and kind
--      (an advisory lock), so parallel requests can't all pass the check.
--   4. A job hidden by moderation keeps its title and description (no edits,
--      no deleting it from the app; hint `job_hidden_locked`) and a snapshot
--      of them lives in private.hidden_jobs, which survives the job's row.
--      Reposting is checked against that snapshot until a moderator
--      restores the job. Empty text never counts as "the same".
--      Work agreed before the job was hidden can still be finished
--      (accepted or in_progress -> completed), so a worker who already did
--      the job is paid; new applications, accepting and starting stay
--      refused (as in 20261211000000_youth_safety.sql).
--   5. Every hide tells the employer and the pending/accepted applicants,
--      including a moderator's 'uphold' on a job reports hadn't hidden yet.
--   6. A moderator's 'restore' clears all reports that counted (open and
--      earlier upheld ones), so one new report doesn't act again at once.
--   7. The moderation views run with the reader's rights (security_invoker),
--      like every other view here; only service_role may read them.
--   8. public.contact_check(other): the app asks before opening a new chat,
--      so an adult isn't left typing into a chat the server will refuse.
--
-- Idempotent: safe to run again.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Who counts as under 18 when writing
-- -----------------------------------------------------------------------------

-- The oldest birth year an account has given (the sign-up one, or an earlier
-- year an operator set). Clients can't lower an account's age below it.
create table if not exists private.birth_year_floor (
  user_id    uuid primary key references public.profiles (id) on delete cascade,
  birth_year int not null
);
revoke all on private.birth_year_floor from public, anon, authenticated;

insert into private.birth_year_floor (user_id, birth_year)
select d.user_id, d.birth_year from public.private_details d where d.birth_year is not null
on conflict (user_id) do nothing;

-- Under 18 for the purpose of writing to someone under 18: a worker whose
-- oldest given birth year still says so. No birth year: an adult.
create or replace function private.is_minor_sender(p_user uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select coalesce((select p.role = 'worker' and extract(year from now())::int - f.birth_year - 1 < 18
                     from public.profiles p
                     join private.birth_year_floor f on f.user_id = p.id
                    where p.id = p_user), false);
$$;

-- One side under 18 and the other not (by the rule above).
create or replace function private.minor_adult(p_a uuid, p_b uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select (private.is_minor(p_a) and not private.is_minor_sender(p_b))
      or (private.is_minor(p_b) and not private.is_minor_sender(p_a));
$$;

create or replace function private.contact_refusal(p_sender uuid, p_other uuid, p_new_conversation boolean)
returns text
language plpgsql stable security definer
set search_path = public, pg_temp
as $$
begin
  if not private.is_minor(p_other) or private.is_minor_sender(p_sender) then
    return null;
  end if;
  if private.is_restricted(p_sender) then
    return 'restricted';
  end if;
  if p_new_conversation
     and not exists (select 1 from public.applications a join public.jobs j on j.id = a.job_id
                      where a.worker_id = p_other and j.employer_id = p_sender and a.status <> 'withdrawn')
     and not exists (select 1 from public.messages m join public.conversations c on c.id = m.conversation_id
                      where m.sender_id = p_other
                        and c.user_a = least(p_sender, p_other) and c.user_b = greatest(p_sender, p_other)) then
    return 'minor_contact';
  end if;
  return null;
end;
$$;

-- A client's change keeps the oldest year; the server's (sign-up, an
-- operator) sets it. Then the person's conversations get their flag again.
create or replace function private.private_details_age_changed()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
begin
  if tg_op = 'UPDATE' and new.birth_year is not distinct from old.birth_year then return null; end if;
  if new.birth_year is not null then
    insert into private.birth_year_floor as f (user_id, birth_year) values (new.user_id, new.birth_year)
    on conflict (user_id) do update
      set birth_year = case when private.from_client() then least(f.birth_year, excluded.birth_year)
                            else excluded.birth_year end;
  end if;
  update public.conversations c set minor_adult = private.minor_adult(c.user_a, c.user_b)
   where (c.user_a = new.user_id or c.user_b = new.user_id)
     and c.minor_adult is distinct from private.minor_adult(c.user_a, c.user_b);
  return null;
end;
$$;

drop trigger if exists private_details_age_changed on public.private_details;
create trigger private_details_age_changed after insert or update of birth_year on public.private_details
  for each row execute function private.private_details_age_changed();

-- -----------------------------------------------------------------------------
-- 2. conversations.minor_adult, always the server's and always current
-- -----------------------------------------------------------------------------

create or replace function private.conversations_safety()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_me    uuid := auth.uid();
  v_other uuid;
  v_why   text;
begin
  new.minor_adult := private.minor_adult(new.user_a, new.user_b);
  if tg_op = 'UPDATE' then return new; end if;
  if not private.from_client() or v_me is null or v_me not in (new.user_a, new.user_b) then
    return new;   -- RLS decides
  end if;
  -- Already there (sent again, or the other person opened it first): the
  -- conflict answers, as before.
  if exists (select 1 from public.conversations c
              where c.id = new.id
                 or (c.user_a = new.user_a and c.user_b = new.user_b and c.job_id is not distinct from new.job_id)) then
    return new;
  end if;
  v_other := case when v_me = new.user_a then new.user_b else new.user_a end;
  v_why := private.contact_refusal(v_me, v_other, true);
  if v_why is not null then perform private.refuse_contact(v_why); end if;
  perform private.rate_limit('conversation');
  return new;
end;
$$;

update public.conversations c set minor_adult = private.minor_adult(c.user_a, c.user_b)
 where c.minor_adult is distinct from private.minor_adult(c.user_a, c.user_b);

-- Asked by the app before it opens a new chat with someone:
-- {"refusal": why the server would refuse it, or null}. The same answer
-- starting the chat would give, so it tells nothing new.
drop function if exists public.contact_check(uuid);
create or replace function public.contact_check(p_other uuid)
returns jsonb
language plpgsql stable security definer
set search_path = public, pg_temp
as $$
declare v_me uuid := auth.uid();
begin
  if v_me is null then
    raise exception 'sign in first' using errcode = '42501';
  end if;
  if exists (select 1 from public.conversations c
              where c.user_a = least(v_me, p_other) and c.user_b = greatest(v_me, p_other) and c.job_id is null) then
    return jsonb_build_object('refusal', null);
  end if;
  return jsonb_build_object('refusal', private.contact_refusal(v_me, p_other, true));
end;
$$;

-- -----------------------------------------------------------------------------
-- 3. Rate limits, one request at a time per account and kind
-- -----------------------------------------------------------------------------

create or replace function private.rate_limit(p_kind text)
returns void
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
declare
  v_me  uuid := auth.uid();
  v_new boolean;
  v_lim record;
  v_n   int;
begin
  if v_me is null then return; end if;
  -- Held until the request's transaction ends, so the next one counts this.
  perform pg_advisory_xact_lock(hashtextextended(v_me::text || ':rate:' || p_kind, 0));
  select coalesce(p.created_at > now() - interval '1 day', true) into v_new from public.profiles p where p.id = v_me;
  v_new := coalesce(v_new, true);
  for v_lim in select * from private.rate_limits where kind = p_kind loop
    select count(*) into v_n from private.rate_events e
     where e.user_id = v_me and e.kind = p_kind and e.at > clock_timestamp() - v_lim.per;
    if v_n >= (case when v_new then v_lim.new_account else v_lim.established end) then
      raise exception using errcode = 'PT429', hint = 'rate_limit', detail = p_kind,
        message = 'You''re sending a lot in a short time. Wait a little and it will go through.';
    end if;
  end loop;
  insert into private.rate_events (user_id, kind) values (v_me, p_kind);
  delete from private.rate_events where user_id = v_me and at < clock_timestamp() - interval '1 day';
end;
$$;

-- -----------------------------------------------------------------------------
-- 4 + 5. Hidden jobs: kept as reported, told to everyone concerned
-- -----------------------------------------------------------------------------

-- What a job said when it was hidden. Kept until a moderator restores it,
-- even if the job's row goes.
create table if not exists private.hidden_jobs (
  job_id          uuid primary key,
  employer_id     uuid not null references public.profiles (id) on delete cascade,
  title           text not null,
  description     text not null,
  title_key       text not null,
  description_key text not null,
  hidden_at       timestamptz not null default now(),
  restored_at     timestamptz
);
create index if not exists hidden_jobs_employer_idx on private.hidden_jobs (employer_id) where restored_at is null;
revoke all on private.hidden_jobs from public, anon, authenticated;

insert into private.hidden_jobs (job_id, employer_id, title, description, title_key, description_key)
select j.id, j.employer_id, j.title, j.description, private.job_text_key(j.title), private.job_text_key(j.description)
  from public.jobs j where j.hidden
on conflict (job_id) do nothing;

create or replace function private.jobs_hidden_changed()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
begin
  if new.hidden and (tg_op = 'INSERT' or not old.hidden) then
    insert into private.hidden_jobs as h (job_id, employer_id, title, description, title_key, description_key)
    values (new.id, new.employer_id, new.title, new.description,
            private.job_text_key(new.title), private.job_text_key(new.description))
    on conflict (job_id) do update
      set title = excluded.title, description = excluded.description, title_key = excluded.title_key,
          description_key = excluded.description_key, hidden_at = now(), restored_at = null;
    if tg_op = 'UPDATE' then perform private.tell_job_hidden(new.id); end if;
  elsif tg_op = 'UPDATE' and old.hidden and not new.hidden then
    update private.hidden_jobs set restored_at = now() where job_id = new.id and restored_at is null;
  end if;
  return null;
end;
$$;

drop trigger if exists jobs_hidden_changed on public.jobs;
create trigger jobs_hidden_changed after insert or update of hidden on public.jobs
  for each row execute function private.jobs_hidden_changed();

-- The employer can't rewrite or delete a hidden job: the moderator reviews
-- what was reported. Closing it, or any other field, is fine.
create or replace function private.jobs_hidden_lock()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
begin
  if not private.from_client() or not old.hidden then
    return case when tg_op = 'DELETE' then old else new end;
  end if;
  if tg_op = 'DELETE'
     or new.title is distinct from old.title or new.description is distinct from old.description then
    raise exception using errcode = '42501', hint = 'job_hidden_locked',
      message = 'This job was hidden after reports. It can''t be edited or deleted until a moderator has reviewed it; '
                'you can close it.';
  end if;
  return new;
end;
$$;

drop trigger if exists jobs_hidden_lock on public.jobs;
create trigger jobs_hidden_lock before update of title, description or delete on public.jobs
  for each row execute function private.jobs_hidden_lock();

-- Reposts are compared with what hidden jobs said. Empty text (the
-- schema allows an empty description) is never "the same".
create or replace function private.jobs_repost_guard()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_title text; v_desc text;
begin
  if not private.from_client() then return new; end if;
  if tg_op = 'UPDATE' and new.title is not distinct from old.title
     and new.description is not distinct from old.description then
    return new;
  end if;
  v_title := private.job_text_key(new.title);
  v_desc := private.job_text_key(new.description);
  if exists (select 1 from private.hidden_jobs h
              where h.employer_id = new.employer_id and h.restored_at is null and h.job_id <> new.id
                and ((v_title <> '' and h.title_key = v_title)
                  or (v_desc <> '' and h.description_key = v_desc))) then
    raise exception using errcode = '42501', hint = 'repost',
      message = 'A job with this title or description was hidden after reports. It can''t be posted again '
                'until a moderator has reviewed it.';
  end if;
  return new;
end;
$$;

-- What the people waiting on a hidden job are told: no new applications
-- or hires; work already agreed can still be finished and paid.
create or replace function private.tell_job_hidden(p_job uuid)
returns void
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
declare v_job public.jobs%rowtype; v_worker uuid;
begin
  select * into v_job from public.jobs where id = p_job;
  if not found then return; end if;
  perform private.notify(v_job.employer_id, 'job_hidden', 'Job hidden after reports',
    format('"%s" was reported and is hidden. It takes no new applications or hires, and can''t be edited '
           'or deleted, until a Gigvanta moderator has reviewed it. Work already agreed can be finished.',
           v_job.title), p_job);
  for v_worker in select a.worker_id from public.applications a
                   where a.job_id = p_job and a.status in ('pending', 'accepted') loop
    perform private.notify(v_worker, 'job_hidden', 'Job on hold',
      format('"%s" was reported and is hidden. Nobody new can be hired for it until a Gigvanta '
             'moderator has reviewed it.', v_job.title), p_job);
  end loop;
end;
$$;

-- As before, but hiding a job tells people through jobs_hidden_changed.
create or replace function private.reports_auto_hide()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_owner uuid; v_count int;
begin
  if new.target_kind in ('user', 'message') then
    v_owner := private.reported_account(new.target_kind, new.target_id);
    if v_owner is not null and v_owner <> new.reporter_id and private.account_reporters(v_owner) >= 3 then
      perform private.restrict_account(v_owner, 'reports');
    end if;
    return null;
  end if;

  if new.target_kind = 'job' then
    select employer_id into v_owner from public.jobs where id = new.target_id;
  elsif new.target_kind = 'post' then
    select author_id into v_owner from public.posts where id = new.target_id;
  elsif new.target_kind = 'comment' then
    select author_id into v_owner from public.post_comments where id = new.target_id;
  else
    return null;
  end if;
  if v_owner is null then return null; end if;

  select count(distinct reporter_id) into v_count
    from public.reports
   where target_kind = new.target_kind and target_id = new.target_id and reporter_id <> v_owner
     and resolution is distinct from 'dismissed';
  if v_count < 3 then return null; end if;

  if new.target_kind = 'job' then
    update public.jobs set hidden = true where id = new.target_id and not hidden;
  elsif new.target_kind = 'post' then
    update public.posts set hidden = true where id = new.target_id and not hidden;
  else
    update public.post_comments set hidden = true where id = new.target_id and not hidden;
  end if;
  return null;
end;
$$;

-- -----------------------------------------------------------------------------
-- 6 + 7. Moderation
-- -----------------------------------------------------------------------------

create or replace view public.moderation_queue with (security_invoker = on) as
select r.target_kind,
       r.target_id,
       count(distinct r.reporter_id)::int as reporters,
       min(r.created_at) as first_reported,
       max(r.created_at) as last_reported,
       array_agg(r.reason order by r.created_at) as reasons,
       case r.target_kind
         when 'job'     then coalesce((select j.hidden from public.jobs j where j.id = r.target_id),
                                      exists (select 1 from private.hidden_jobs h
                                               where h.job_id = r.target_id and h.restored_at is null))
         when 'post'    then (select p.hidden from public.posts p where p.id = r.target_id)
         when 'comment' then (select c.hidden from public.post_comments c where c.id = r.target_id)
         else private.is_restricted(private.reported_account(r.target_kind, r.target_id))
       end as acted_on,
       case r.target_kind
         when 'job'     then coalesce((select j.employer_id from public.jobs j where j.id = r.target_id),
                                      (select h.employer_id from private.hidden_jobs h where h.job_id = r.target_id))
         when 'post'    then (select p.author_id from public.posts p where p.id = r.target_id)
         when 'comment' then (select c.author_id from public.post_comments c where c.id = r.target_id)
         else private.reported_account(r.target_kind, r.target_id)
       end as account_id,
       case r.target_kind
         -- A hidden job: the text as it was when it was hidden.
         when 'job'     then coalesce((select h.title || E'\n' || h.description from private.hidden_jobs h
                                        where h.job_id = r.target_id and h.restored_at is null),
                                      (select j.title || E'\n' || j.description from public.jobs j
                                        where j.id = r.target_id))
         when 'post'    then (select p.body from public.posts p where p.id = r.target_id)
         when 'comment' then (select c.body from public.post_comments c where c.id = r.target_id)
         when 'message' then (select m.body from public.messages m where m.id = r.target_id)
         when 'user'    then (select pr.display_name || coalesce(E'\n' || pr.bio, '')
                                from public.profiles pr where pr.id = r.target_id)
       end as content
  from public.reports r
 where r.resolution is null
 group by r.target_kind, r.target_id;

revoke all on public.moderation_queue from public, anon, authenticated;
grant select on public.moderation_queue to service_role;

alter view public.moderation_restrictions set (security_invoker = on);
revoke all on public.moderation_restrictions from public, anon, authenticated;
grant select on public.moderation_restrictions to service_role;

-- What the views read, for the one role allowed to read them.
grant select on private.account_restrictions, private.hidden_jobs to service_role;

-- As in 20261211000000_youth_safety.sql, with:
--   'uphold' on a job that isn't hidden yet hides it and tells its employer
--   and applicants (jobs_hidden_changed);
--   'restore' clears every report that counted, also ones upheld before (an
--   appeal), so the next single report doesn't act again at once; a hidden
--   job's kept text stops blocking reposts even if the job is gone.
-- Reporters whose report was still open are told. Returns how many open
-- reports were reviewed.
create or replace function public.moderation_resolve(p_target_kind text, p_target_id uuid, p_decision text,
                                                     p_note text default null)
returns int
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
declare
  v_account   uuid;
  v_n         int;
  v_reporters uuid[];
  v_reporter  uuid;
begin
  if p_decision not in ('restore', 'uphold') then
    raise exception 'decision must be restore or uphold' using errcode = '22023';
  end if;
  if p_target_kind not in ('job', 'post', 'comment', 'user', 'message') then
    raise exception 'unknown target kind %', p_target_kind using errcode = '22023';
  end if;
  v_account := private.reported_account(p_target_kind, p_target_id);

  if p_target_kind = 'job' then
    update public.jobs set hidden = (p_decision = 'uphold')
     where id = p_target_id and hidden is distinct from (p_decision = 'uphold');
    if p_decision = 'restore' then
      update private.hidden_jobs set restored_at = now() where job_id = p_target_id and restored_at is null;
    end if;
  elsif p_target_kind = 'post' then
    update public.posts set hidden = (p_decision = 'uphold') where id = p_target_id;
  elsif p_target_kind = 'comment' then
    update public.post_comments set hidden = (p_decision = 'uphold') where id = p_target_id;
  elsif v_account is not null then
    if p_decision = 'uphold' then
      perform private.restrict_account(v_account, 'moderator');
    else
      update private.account_restrictions set lifted_at = now(), note = p_note
       where user_id = v_account and lifted_at is null;
    end if;
  end if;

  -- The open reports about this item: reviewed now, their reporters told.
  with done as (
    update public.reports set resolution = case when p_decision = 'uphold' then 'upheld' else 'dismissed' end,
                              reviewed_at = now()
     where target_kind = p_target_kind and target_id = p_target_id and resolution is null
    returning reporter_id)
  select count(*), coalesce(array_agg(distinct reporter_id), '{}') into v_n, v_reporters from done;

  if p_decision = 'restore' then
    -- Upheld earlier (an appeal): those no longer count either.
    update public.reports set resolution = 'dismissed', reviewed_at = now()
     where target_kind = p_target_kind and target_id = p_target_id and resolution = 'upheld';
    -- Lifting an account's limit clears every report that counted towards it.
    if v_account is not null and p_target_kind in ('user', 'message') then
      update public.reports r set resolution = 'dismissed', reviewed_at = now()
       where r.resolution is distinct from 'dismissed'
         and ((r.target_kind = 'user' and r.target_id = v_account)
           or (r.target_kind = 'message'
               and exists (select 1 from public.messages m where m.id = r.target_id and m.sender_id = v_account)));
    end if;
  end if;

  foreach v_reporter in array v_reporters loop
    perform private.notify(v_reporter, 'report_reviewed', 'Your report was reviewed',
      case when p_decision = 'uphold'
           then 'Thanks for reporting. A Gigvanta moderator agreed and took action.'
           else 'Thanks for reporting. A Gigvanta moderator looked at it and found no rule broken.' end, null);
  end loop;
  return v_n;
end;
$$;

-- -----------------------------------------------------------------------------
-- 8. Privileges
-- -----------------------------------------------------------------------------

revoke all on function private.is_minor_sender(uuid) from public, anon, authenticated;
revoke all on function private.minor_adult(uuid, uuid) from public, anon, authenticated;
revoke all on function private.contact_refusal(uuid, uuid, boolean) from public, anon, authenticated;
revoke all on function private.private_details_age_changed() from public, anon, authenticated;
revoke all on function private.conversations_safety() from public, anon, authenticated;
revoke all on function private.rate_limit(text) from public, anon, authenticated;
revoke all on function private.jobs_hidden_changed() from public, anon, authenticated;
revoke all on function private.jobs_hidden_lock() from public, anon, authenticated;
revoke all on function private.jobs_repost_guard() from public, anon, authenticated;
revoke all on function private.tell_job_hidden(uuid) from public, anon, authenticated;
revoke all on function private.reports_auto_hide() from public, anon, authenticated;
revoke all on function public.moderation_resolve(text, uuid, text, text) from public, anon, authenticated;
grant execute on function public.moderation_resolve(text, uuid, text, text) to service_role;
revoke all on function public.contact_check(uuid) from public, anon;
grant execute on function public.contact_check(uuid) to authenticated, service_role;

notify pgrst, 'reload schema';
