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
--   * other people's notifications that named the person keep their place
--     but say "Former member" instead of the name;
--   * reports about the person, or about what they wrote or posted, go too
--     (what they pointed at is gone).
-- Nothing is kept for later, also not for a minor: there is no grace period
-- and no copy. It answers 'deleted', 'wrong_password' or
-- 'too_many_attempts' (five wrong passwords in 15 minutes; the check is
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

create or replace function public.delete_my_account(p_password text)
returns text
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
declare
  v_uid   uuid := auth.uid();
  v_check text;
  v_full  text;
begin
  v_check := private.check_my_password(p_password);
  if v_check <> 'ok' then
    return v_check;
  end if;

  -- Other people's notifications from this person no longer name them.
  perform private.rename_in_notifications(v_uid, 'Former member');
  -- Older ones that say who they are from only in the text (as Private
  -- profile masks them, 20261204000000_qa_fixes.sql).
  select private.format_display_name(full_name, false) into v_full
    from public.private_details where user_id = v_uid;
  if coalesce(v_full, '') <> '' then
    update public.notifications
       set title = replace(title, v_full, 'Former member'), body = replace(body, v_full, 'Former member')
     where user_id <> v_uid and actor_id is null
       and (strpos(title, v_full) > 0 or strpos(body, v_full) > 0);
  end if;

  -- Reports about the person or what they wrote: what they point at goes.
  delete from public.reports r
   where (r.target_kind = 'user' and r.target_id = v_uid)
      or (r.target_kind = 'job' and r.target_id in (select id from public.jobs where employer_id = v_uid))
      or (r.target_kind = 'post' and r.target_id in (select id from public.posts where author_id = v_uid))
      or (r.target_kind = 'comment' and r.target_id in (select id from public.post_comments where author_id = v_uid))
      or (r.target_kind = 'message' and r.target_id in (select id from public.messages where sender_id = v_uid));

  delete from private.password_checks where user_id = v_uid;
  -- Everything else follows by the foreign keys (profiles -> auth.users,
  -- every table -> profiles, all on delete cascade).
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
