-- Gigvanta: people can delete their account and download their data
-- themselves, from Settings in the app.
--
-- Until now only an operator with the service key could remove an account,
-- and nobody could get a copy of what the server keeps about them. Gigvanta
-- is used by young people from 15, so both are self-service now (GDPR
-- articles 15, 17 and 20). Changing the password or email and resetting a
-- forgotten password use the Auth API itself (PUT /auth/v1/user,
-- POST /auth/v1/recover, POST /auth/v1/verify) and need nothing here.
--
-- public.delete_my_account(p_password) deletes the signed-in account at
-- once, after checking its password, following the retention rules in
-- docs/ONLINE_DESIGN.md ("Deleting an account"):
--   * the auth user (email, password, sessions) and with it, by the
--     existing foreign keys, the profile, private details (full name, year
--     of birth, phone, hidden categories), jobs posted (and every
--     application to them), applications, conversations and their messages,
--     reviews written and received, saved jobs, blocks, reports filed,
--     posts, comments, likes, notifications received, and the payment
--     records of the applications that go;
--   * other people's notifications from the person (notifications.actor_id,
--     filled in first where it was missing) keep their place but say
--     "Former member" where the name was; no other text is touched;
--   * kept for moderators, for one year and without names (GDPR art.
--     17(3)(b) and (e): safeguarding minors, legal claims), in
--     private.deleted_accounts and private.retained_records: reports about
--     the person or what they wrote stay as they are, with a copy of what
--     was reported; reports they filed; and, when an adult deletes their
--     account, their conversations with someone who may be under 18; with a
--     hash of the email, so that the same email signing up again can be
--     recognised. Each deletion first removes what is past its year.
-- It answers 'deleted', 'wrong_password' or 'too_many_attempts' (five
-- wrong passwords in 15 minutes, also when tried in parallel; the check is
-- slow on purpose, and so cannot be used to guess a password with a stolen
-- session).
--
-- public.export_my_data() returns, as one JSON document, everything the
-- server keeps that the person wrote or that is about them.

create table if not exists private.password_checks (
  user_id    uuid not null,
  checked_at timestamptz not null default now()
);
create index if not exists password_checks_user_idx on private.password_checks (user_id, checked_at);
revoke all on private.password_checks from public, anon, authenticated;

-- Whether p_password is the signed-in person's password: 'ok',
-- 'wrong_password' or 'too_many_attempts'. A wrong one is counted.
create or replace function private.check_my_password(p_password text)
returns text
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
declare
  v_uid  uuid := auth.uid();
  v_hash text;
begin
  if v_uid is null then
    raise exception 'sign in first' using errcode = '42501';
  end if;
  -- One check at a time per person, so parallel guesses are all counted.
  perform pg_advisory_xact_lock(hashtext('check_my_password'), hashtext(v_uid::text));
  delete from private.password_checks where checked_at < now() - interval '1 day';
  if (select count(*) from private.password_checks
       where user_id = v_uid and checked_at > now() - interval '15 minutes') >= 5 then
    return 'too_many_attempts';
  end if;
  select encrypted_password into v_hash from auth.users where id = v_uid;
  if v_hash is null or v_hash = '' or p_password is null
     or extensions.crypt(p_password, v_hash) <> v_hash then
    insert into private.password_checks (user_id) values (v_uid);
    return 'wrong_password';
  end if;
  return 'ok';
end;
$$;

revoke all on function private.check_my_password(text) from public, anon, authenticated;

-- What is kept of a deleted account, for moderators only (read in the
-- database; the private schema is not served by the API).
create table if not exists private.deleted_accounts (
  account_id   uuid primary key,          -- the deleted account's id, now a pseudonym
  email_sha256 text not null,             -- hex sha256 of the lower-case email
  was_minor    boolean not null,          -- may have been under 18
  deleted_at   timestamptz not null default now(),
  keep_until   timestamptz not null default now() + interval '1 year'
);
create table if not exists private.retained_records (
  id         uuid primary key default gen_random_uuid(),
  account_id uuid not null references private.deleted_accounts (account_id) on delete cascade,
  kind       text not null,               -- report_filed, reported_user, reported_job, reported_post,
                                          -- reported_comment, reported_message, conversation_with_minor
  record     jsonb not null
);
create index if not exists retained_records_account_idx on private.retained_records (account_id);
create index if not exists deleted_accounts_email_idx on private.deleted_accounts (email_sha256);
revoke all on private.deleted_accounts, private.retained_records from public, anon, authenticated;

-- Whether someone may be under 18 (by the conservative age, as
-- private.worker_max_age counts it).
create or replace function private.may_be_minor(p_user uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select coalesce((select extract(year from now())::int - d.birth_year - 1 < 18
                     from public.private_details d where d.user_id = p_user and d.birth_year is not null), false);
$$;

revoke all on function private.may_be_minor(uuid) from public, anon, authenticated;

create or replace function public.delete_my_account(p_password text)
returns text
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
declare
  v_uid   uuid := auth.uid();
  v_check text;
  v_name  text;
  v_minor boolean;
begin
  v_check := private.check_my_password(p_password);
  if v_check <> 'ok' then
    return v_check;
  end if;

  -- Other people's notifications from this person no longer name them:
  -- only the name in the ones they sent (found first where the sender
  -- wasn't recorded), nothing else.
  select display_name into v_name from public.profiles where id = v_uid;
  perform private.attribute_notifications(v_uid);
  perform private.rename_in_notifications(v_uid, v_name, 'Former member');

  -- Kept for moderators, without names (docs/ONLINE_DESIGN.md).
  delete from private.deleted_accounts where keep_until < now();
  v_minor := private.may_be_minor(v_uid);
  insert into private.deleted_accounts (account_id, email_sha256, was_minor)
  select v_uid, encode(extensions.digest(lower(coalesce(u.email, '')), 'sha256'), 'hex'), v_minor
    from auth.users u where u.id = v_uid
  on conflict (account_id) do nothing;
  insert into private.retained_records (account_id, kind, record)
  select v_uid, 'report_filed', to_jsonb(r) from public.reports r where r.reporter_id = v_uid
  union all
  select v_uid, 'reported_user', to_jsonb(p) - 'display_name' from public.profiles p
   where p.id = v_uid and exists (select 1 from public.reports r where r.target_kind = 'user' and r.target_id = v_uid)
  union all
  select v_uid, 'reported_job', to_jsonb(j) from public.jobs j
   where j.employer_id = v_uid and exists (select 1 from public.reports r where r.target_kind = 'job' and r.target_id = j.id)
  union all
  select v_uid, 'reported_post', to_jsonb(p) from public.posts p
   where p.author_id = v_uid and exists (select 1 from public.reports r where r.target_kind = 'post' and r.target_id = p.id)
  union all
  select v_uid, 'reported_comment', to_jsonb(c) from public.post_comments c
   where c.author_id = v_uid
     and exists (select 1 from public.reports r where r.target_kind = 'comment' and r.target_id = c.id)
  union all
  select v_uid, 'reported_message', to_jsonb(m) from public.messages m
   where m.sender_id = v_uid
     and exists (select 1 from public.reports r where r.target_kind = 'message' and r.target_id = m.id)
  union all
  -- An adult's conversations with a minor: the minor's copy goes with the
  -- account, so it is kept here.
  select v_uid, 'conversation_with_minor',
         jsonb_build_object('conversation', to_jsonb(c),
                            'messages', coalesce((select jsonb_agg(to_jsonb(m) order by m.created_at)
                                                    from public.messages m where m.conversation_id = c.id), '[]'))
    from public.conversations c
   where not v_minor and v_uid in (c.user_a, c.user_b)
     and private.may_be_minor(case when c.user_a = v_uid then c.user_b else c.user_a end)
     and exists (select 1 from public.messages m where m.conversation_id = c.id);

  delete from private.password_checks where user_id = v_uid;
  -- Everything else follows by the foreign keys (profiles -> auth.users,
  -- every table -> profiles, all on delete cascade). Reports about the
  -- person or what they wrote have no foreign key to it and stay.
  delete from auth.users where id = v_uid;
  return 'deleted';
end;
$$;

revoke all on function public.delete_my_account(text) from public, anon, authenticated;
grant execute on function public.delete_my_account(text) to authenticated;

create or replace function public.export_my_data()
returns jsonb
language plpgsql stable security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'sign in first' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'format', 'gigvanta-export-1',
    'exported_at', now(),
    'account', (select jsonb_build_object('id', u.id, 'email', u.email, 'new_email', nullif(u.email_change, ''),
                                          'created_at', u.created_at, 'last_sign_in_at', u.last_sign_in_at)
                  from auth.users u where u.id = v_uid),
    'profile', (select to_jsonb(p) from public.profiles p where p.id = v_uid),
    'private_details', (select to_jsonb(d) from public.private_details d where d.user_id = v_uid),
    'jobs', coalesce((select jsonb_agg(to_jsonb(j) order by j.created_at)
                        from public.jobs j where j.employer_id = v_uid), '[]'),
    'applications', coalesce((select jsonb_agg(to_jsonb(a) order by a.created_at)
                                from public.applications a where a.worker_id = v_uid), '[]'),
    'conversations', coalesce((select jsonb_agg(to_jsonb(c) order by c.created_at)
                                 from public.conversations c where v_uid in (c.user_a, c.user_b)), '[]'),
    'messages', coalesce((select jsonb_agg(to_jsonb(m) order by m.created_at)
                            from public.messages m
                            join public.conversations c on c.id = m.conversation_id
                           where v_uid in (c.user_a, c.user_b)), '[]'),
    'reviews_written', coalesce((select jsonb_agg(to_jsonb(r) order by r.created_at)
                                   from public.reviews r where r.reviewer_id = v_uid), '[]'),
    'reviews_received', coalesce((select jsonb_agg(to_jsonb(r) order by r.created_at)
                                    from public.reviews r where r.target_id = v_uid), '[]'),
    'transactions', coalesce((select jsonb_agg(to_jsonb(t) order by t.created_at)
                                from public.transactions t
                                join public.applications a on a.id = t.application_id
                                join public.jobs j on j.id = a.job_id
                               where v_uid in (a.worker_id, j.employer_id)), '[]'),
    'saved_jobs', coalesce((select jsonb_agg(to_jsonb(s) order by s.created_at)
                              from public.saved_jobs s where s.user_id = v_uid), '[]'),
    'blocked_users', coalesce((select jsonb_agg(to_jsonb(b) order by b.created_at)
                                 from public.blocked_users b where b.blocker_id = v_uid), '[]'),
    'reports', coalesce((select jsonb_agg(to_jsonb(r) order by r.created_at)
                           from public.reports r where r.reporter_id = v_uid), '[]'),
    'posts', coalesce((select jsonb_agg(to_jsonb(p) order by p.created_at)
                         from public.posts p where p.author_id = v_uid), '[]'),
    'post_comments', coalesce((select jsonb_agg(to_jsonb(c) order by c.created_at)
                                 from public.post_comments c where c.author_id = v_uid), '[]'),
    'post_likes', coalesce((select jsonb_agg(to_jsonb(l) order by l.created_at)
                              from public.post_likes l where l.user_id = v_uid), '[]'),
    'notifications', coalesce((select jsonb_agg(to_jsonb(n) order by n.created_at)
                                 from public.notifications n where n.user_id = v_uid), '[]'));
end;
$$;

revoke all on function public.export_my_data() from public, anon, authenticated;
grant execute on function public.export_my_data() to authenticated;

notify pgrst, 'reload schema';
