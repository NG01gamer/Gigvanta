-- Slower contact between young people, and the same answer for anyone the
-- caller can't see.
--
--   1. private.minor_contact_settings: one row of numbers the owner can
--      change with an UPDATE in the SQL editor (supabase/README.md). Defaults:
--      an account younger than 14 days opens at most 3 new chats a day with
--      people who may be under 18, an older one 10; 2 reporters who may be
--      under 18 limit a young sender.
--   2. A young sender (unrestricted) who opens a chat with someone who may be
--      under 18 and has no chat with them yet counts a 'minor_chat' event;
--      over the day's cap the chat is refused with 429 hint rate_limit,
--      detail minor_chat. Chats with adults are not counted.
--   3. Between two people under 18, the one who wrote first sends one message
--      and waits for the reply before writing again (403 hint
--      teen_reply_needed). Once both have written, both write freely.
--   4. Someone the caller can't see (no such account, or one who may be under
--      18 and has nothing to do with the caller, private.related_to) gets the
--      same answer from rpc/contact_check ({"refusal":"unavailable"},
--      counted) and from a new chat (403 header X-Gigvanta-Refusal
--      unavailable, counted, no foreign-key 409), so neither tells whether an
--      account exists. Young unrestricted callers still hear null, uncounted.
--   5. Reporters are counted by a normalised email (private.email_key:
--      lower case, no "+tag", and for Gmail no dots and one domain), live and
--      deleted alike (private.deleted_accounts.reporter_sha256, filled before
--      the row is inserted while auth.users still has the address).
--   6. A young sender reported by 2 (minor_reporters) people who may be under
--      18 is limited ('restricted' toward everyone under 18), as 3 reporters
--      of any age already limit anyone.
--
-- Redefined from their newest bodies: private.contact_refusal,
-- private.conversations_safety and public.contact_check
-- (20261227000000_safety_highs.sql), private.refuse_contact
-- (20261224100000_minor_privacy.sql), private.reporter_key
-- (20261212000200_report_evidence_and_limits.sql), private.reports_auto_hide
-- (20261224200000_review_safety.sql). Safe to run again.

-- -----------------------------------------------------------------------------
-- 1. The numbers
-- -----------------------------------------------------------------------------

create table if not exists private.minor_contact_settings (
  id                      boolean primary key default true check (id),
  new_account_days        int not null default 14 check (new_account_days > 0),
  new_chats_per_day_new   int not null default 3 check (new_chats_per_day_new > 0),
  new_chats_per_day       int not null default 10 check (new_chats_per_day > 0),
  minor_reporters         int not null default 2 check (minor_reporters > 0)
);
revoke all on private.minor_contact_settings from public, anon, authenticated;
insert into private.minor_contact_settings (id) values (true) on conflict (id) do nothing;

-- -----------------------------------------------------------------------------
-- 2. and 3. Young people with each other
-- -----------------------------------------------------------------------------

-- As in 20261227000000_safety_highs.sql; a young sender writing to someone
-- under 18 in a chat where only they have written so far waits for a reply
-- ('teen_reply_needed').
create or replace function private.contact_refusal(p_sender uuid, p_other uuid, p_new_conversation boolean)
returns text
language plpgsql stable security definer
set search_path = public, pg_temp
as $$
begin
  if not private.is_minor(p_other) then
    return null;
  end if;
  if private.is_restricted(p_sender) then
    return 'restricted';
  end if;
  if private.is_minor_sender(p_sender) then
    if not p_new_conversation
       and exists (select 1 from public.messages m join public.conversations c on c.id = m.conversation_id
                    where m.sender_id = p_sender
                      and c.user_a = least(p_sender, p_other) and c.user_b = greatest(p_sender, p_other))
       and not exists (select 1 from public.messages m join public.conversations c on c.id = m.conversation_id
                        where m.sender_id = p_other
                          and c.user_a = least(p_sender, p_other) and c.user_b = greatest(p_sender, p_other)) then
      return 'teen_reply_needed';
    end if;
    return null;
  end if;
  if private.needs_reply_again(p_sender, p_other) then
    return 'minor_reply_needed';
  end if;
  if p_new_conversation
     and not exists (select 1 from public.applications a join public.jobs j on j.id = a.job_id
                      where a.worker_id = p_other and j.employer_id = p_sender and a.status <> 'withdrawn')
     and not exists (select 1 from public.messages m join public.conversations c on c.id = m.conversation_id
                      where m.sender_id = p_other
                        and c.user_a = least(p_sender, p_other) and c.user_b = greatest(p_sender, p_other)) then
    return 'minor_contact';
  end if;
  if private.employer_unconfirmed(p_sender)
     and not exists (select 1 from public.conversations c
                      where c.user_a = least(p_sender, p_other) and c.user_b = greatest(p_sender, p_other)) then
    return 'adult_unconfirmed';
  end if;
  return null;
end;
$$;

revoke all on function private.contact_refusal(uuid, uuid, boolean) from public, anon, authenticated;

-- As in 20261224100000_minor_privacy.sql, with teen_reply_needed and
-- unavailable.
create or replace function private.refuse_contact(p_why text)
returns void
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if p_why = 'restricted' then
    raise exception using errcode = '42501', hint = 'restricted',
      message = 'After several reports this account can''t message people under 18 until a moderator has reviewed them.';
  end if;
  if p_why = 'minor_reply_needed' then
    raise exception using errcode = '42501', hint = 'minor_reply_needed',
      message = 'Your year of birth was corrected, so you now count as an adult: you can write to this person '
                'again once they write to you.';
  end if;
  if p_why = 'adult_unconfirmed' then
    raise exception using errcode = '42501', hint = 'adult_unconfirmed',
      message = 'Employers on Gigvanta must be 18 or over. Confirm your year of birth first, then write to '
                'people under 18.';
  end if;
  if p_why = 'teen_reply_needed' then
    raise exception using errcode = '42501', hint = 'teen_reply_needed',
      message = 'You can send one message to someone under 18 you haven''t talked to before. Wait for their reply '
                'before you write again.';
  end if;
  if p_why = 'unavailable' then
    raise exception using errcode = '42501', hint = 'unavailable',
      message = 'This person isn''t available.';
  end if;
  raise exception using errcode = '42501', hint = 'minor_contact',
    message = 'Adults can only start a chat with someone under 18 who applied to their job or wrote to them first.';
end;
$$;

revoke all on function private.refuse_contact(text) from public, anon, authenticated;

-- Whether the caller may see this person at all: an account that exists and
-- either isn't possibly under 18 or has something to do with the caller (as
-- the profiles policy says).
create or replace function private.contact_visible(p_me uuid, p_other uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (select 1 from public.profiles p where p.id = p_other)
     and (not private.possibly_minor(p_other) or private.related_to(p_me, p_other));
$$;

revoke all on function private.contact_visible(uuid, uuid) from public, anon, authenticated;

-- As in 20261227000000_safety_highs.sql, with two changes. A young sender's
-- new chat with someone who may be under 18 (no chat between them yet)
-- counts against the day's cap of private.minor_contact_settings (429
-- detail minor_chat). And for everyone else, someone the caller can't see
-- (private.contact_visible) gets the 'unavailable' refusal, counted, after
-- both limits: a random id and a hidden young person get the same answer.
create or replace function private.conversations_safety()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_me    uuid := auth.uid();
  v_other uuid;
  v_why   text;
  v_set   private.minor_contact_settings;
  v_cap   int;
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
                 or (c.user_a = new.user_a and c.user_b = new.user_b and c.job_id is not distinct from new.job_id
                     and c.former_job_id is null)) then
    return new;
  end if;
  v_other := case when v_me = new.user_a then new.user_b else new.user_a end;
  -- A young person may start a chat with anyone, unless their account is
  -- limited (then as below); new chats with other young people are capped.
  if private.is_minor_sender(v_me) and not private.is_restricted(v_me) then
    if private.possibly_minor(v_other)
       and not exists (select 1 from public.conversations c
                        where c.user_a = new.user_a and c.user_b = new.user_b) then
      perform pg_advisory_xact_lock(hashtextextended(v_me::text || ':rate:minor_chat', 0));
      select * into v_set from private.minor_contact_settings where id;
      v_cap := case when (select p.created_at from public.profiles p where p.id = v_me)
                         > now() - make_interval(days => coalesce(v_set.new_account_days, 14))
                    then coalesce(v_set.new_chats_per_day_new, 3)
                    else coalesce(v_set.new_chats_per_day, 10) end;
      if (select count(*) from private.rate_events e
           where e.user_id = v_me and e.kind = 'minor_chat' and e.at > clock_timestamp() - interval '1 day') >= v_cap then
        raise exception using errcode = 'PT429', hint = 'rate_limit', detail = 'minor_chat',
          message = 'You''re sending a lot in a short time. Wait a little and it will go through.';
      end if;
      insert into private.rate_events (user_id, kind) values (v_me, 'minor_chat');
    end if;
    perform private.rate_limit('conversation');
    return new;
  end if;
  -- Both limits before the answer, so that over either one every new chat
  -- gets the same 429, whoever it is with.
  perform private.rate_limit_check('contact_check');
  perform private.rate_limit_check('conversation');
  if not private.contact_visible(v_me, v_other) then
    perform private.rate_limit('contact_check');
    perform private.refuse_contact_quietly('unavailable');
    return null;
  end if;
  v_why := private.contact_refusal(v_me, v_other, true);
  if v_why is not null then
    perform private.rate_limit('contact_check');
    perform private.refuse_contact_quietly(v_why);
    return null;
  end if;
  perform private.rate_limit('conversation');
  return new;
end;
$$;

revoke all on function private.conversations_safety() from public, anon, authenticated;

-- As in 20261227000000_safety_highs.sql; about someone new the caller can't
-- see (private.contact_visible), the answer is 'unavailable', counted like
-- any other answer about someone new.
create or replace function public.contact_check(p_other uuid)
returns jsonb
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
declare v_me uuid := auth.uid();
begin
  if v_me is null then
    raise exception 'sign in first' using errcode = '42501';
  end if;
  if private.is_minor_sender(v_me) and not private.is_restricted(v_me) then
    return jsonb_build_object('refusal', null);
  end if;
  if exists (select 1 from public.conversations c
              where c.user_a = least(v_me, p_other) and c.user_b = greatest(v_me, p_other)
                and c.job_id is null and c.former_job_id is null) then
    return jsonb_build_object('refusal', private.contact_refusal(v_me, p_other, false));
  end if;
  if exists (select 1 from public.conversations c
              where c.user_a = least(v_me, p_other) and c.user_b = greatest(v_me, p_other)) then
    perform private.rate_limit_check('contact_check');
    perform private.rate_limit_check('conversation');
    return jsonb_build_object('refusal', private.contact_refusal(v_me, p_other, false));
  end if;
  perform private.rate_limit('contact_check');
  if not private.contact_visible(v_me, p_other) then
    return jsonb_build_object('refusal', 'unavailable');
  end if;
  return jsonb_build_object('refusal', private.contact_refusal(v_me, p_other, true));
end;
$$;

revoke all on function public.contact_check(uuid) from public, anon;
grant execute on function public.contact_check(uuid) to authenticated, service_role;

-- -----------------------------------------------------------------------------
-- 5. One reporter per email
-- -----------------------------------------------------------------------------

-- An email as one person: lower case, no spaces around it, no "+tag" in the
-- local part, and for Gmail (gmail.com, googlemail.com) no dots and the one
-- domain gmail.com. Other domains keep their dots.
create or replace function private.email_key(p_email text)
returns text
language plpgsql immutable
set search_path = ''
as $$
declare
  v_e   text := lower(btrim(coalesce(p_email, '')));
  v_at  int;
  v_loc text;
  v_dom text;
begin
  if position('@' in v_e) = 0 then
    return v_e;
  end if;
  v_at := char_length(v_e) - position('@' in reverse(v_e)) + 1;
  v_loc := split_part(left(v_e, v_at - 1), '+', 1);
  v_dom := substr(v_e, v_at + 1);
  if v_dom in ('gmail.com', 'googlemail.com') then
    v_loc := replace(v_loc, '.', '');
    v_dom := 'gmail.com';
  end if;
  return v_loc || '@' || v_dom;
end;
$$;

revoke all on function private.email_key(text) from public, anon, authenticated;

alter table private.deleted_accounts add column if not exists reporter_sha256 text;

-- The deleted account's reporter key, while auth.users still has the email
-- (delete_my_account inserts the row before the user goes).
create or replace function private.deleted_accounts_reporter_key()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if new.reporter_sha256 is null then
    select encode(extensions.digest(private.email_key(u.email), 'sha256'), 'hex') into new.reporter_sha256
      from auth.users u where u.id = new.account_id and coalesce(btrim(u.email), '') <> '';
  end if;
  return new;
end;
$$;

revoke all on function private.deleted_accounts_reporter_key() from public, anon, authenticated;

drop trigger if exists deleted_accounts_reporter_key on private.deleted_accounts;
create trigger deleted_accounts_reporter_key before insert on private.deleted_accounts
  for each row execute function private.deleted_accounts_reporter_key();

-- As in 20261212000200_report_evidence_and_limits.sql; the email is
-- normalised (private.email_key), and a deleted account's key is the one
-- kept at its deletion (older rows: the plain email's hash).
create or replace function private.reporter_key(p_reporter uuid, p_former uuid)
returns text
language sql stable security definer
set search_path = public, pg_temp
as $$
  select case
           when p_reporter is not null then
             coalesce((select encode(extensions.digest(private.email_key(u.email), 'sha256'), 'hex')
                         from auth.users u where u.id = p_reporter and coalesce(btrim(u.email), '') <> ''),
                      p_reporter::text)
           when p_former is not null then
             coalesce((select coalesce(d.reporter_sha256, d.email_sha256) from private.deleted_accounts d
                        where d.account_id = p_former
                          and d.email_sha256 <> encode(extensions.digest('', 'sha256'), 'hex')),
                      p_former::text)
         end;
$$;

revoke all on function private.reporter_key(uuid, uuid) from public, anon, authenticated;
grant execute on function private.reporter_key(uuid, uuid) to service_role;

-- -----------------------------------------------------------------------------
-- 6. Young reporters limit a young sender
-- -----------------------------------------------------------------------------

-- As private.account_reporters (20261213000100_own_reports_closed_and_job_chat_checks.sql),
-- counting only reporters who may be under 18 (a deleted one: as it was
-- when deleted).
create or replace function private.account_minor_reporters(p_user uuid)
returns int
language sql stable security definer
set search_path = public, pg_temp
as $$
  select count(distinct private.reporter_key(r.reporter_id, r.former_reporter_id))::int
    from public.reports r
   where not r.own
     and r.resolution is distinct from 'dismissed'
     and ((r.reporter_id is not null and private.possibly_minor(r.reporter_id))
          or (r.reporter_id is null
              and exists (select 1 from private.deleted_accounts d
                           where d.account_id = r.former_reporter_id and d.was_minor)))
     and ((r.target_kind = 'user' and r.target_id = p_user)
       or (r.target_kind = 'message'
           and (exists (select 1 from public.messages m where m.id = r.target_id and m.sender_id = p_user)
                or private.retained_report_target('message', r.target_id) ->> 'sender_id' = p_user::text)));
$$;

revoke all on function private.account_minor_reporters(uuid) from public, anon, authenticated;
grant execute on function private.account_minor_reporters(uuid) to service_role;

-- As in 20261224200000_review_safety.sql; a young sender is also limited by
-- private.minor_contact_settings.minor_reporters reporters who may be under 18.
create or replace function private.reports_auto_hide()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_owner uuid; v_count int;
begin
  if new.own then return null; end if;
  if new.target_kind in ('user', 'message') then
    v_owner := private.reported_account(new.target_kind, new.target_id);
    if v_owner is not null
       and (private.account_reporters(v_owner) >= 3
            or (private.is_minor_sender(v_owner)
                and private.account_minor_reporters(v_owner)
                    >= coalesce((select s.minor_reporters from private.minor_contact_settings s where s.id), 2))) then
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
  elsif new.target_kind = 'review' then
    select reviewer_id into v_owner from public.reviews where id = new.target_id;
  else
    return null;
  end if;
  if v_owner is null then return null; end if;

  select count(distinct private.reporter_key(reporter_id, former_reporter_id)) into v_count
    from public.reports
   where target_kind = new.target_kind and target_id = new.target_id
     and not own
     and resolution is distinct from 'dismissed';
  if v_count < 3 then return null; end if;

  if new.target_kind = 'job' then
    update public.jobs set hidden = true where id = new.target_id and not hidden;
  elsif new.target_kind = 'post' then
    update public.posts set hidden = true where id = new.target_id and not hidden;
  elsif new.target_kind = 'review' then
    update public.reviews set hidden = true where id = new.target_id and not hidden;
  else
    update public.post_comments set hidden = true where id = new.target_id and not hidden;
  end if;
  return null;
end;
$$;

revoke all on function private.reports_auto_hide() from public, anon, authenticated;

notify pgrst, 'reload schema';
