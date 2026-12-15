-- Private customer support
--
-- Questions about an account, personal data, safety or employer verification
-- go to Gigvanta privately (website #/support) instead of a public GitHub
-- issue. A request is kept in private.support_requests, which nobody but the
-- definer functions below and the service role can read:
--
--   rpc/submit_support_request   anyone: a topic, a message of 20 to 4000
--                                characters and, signed out, an email address
--                                to answer to. Signed in: the account's own
--                                rate limit (`support`, 3 an hour and 5 a day
--                                in the first day, then 5 and 10). Signed out:
--                                at most 3 an hour from one network address
--                                (kept only as a keyed hash), 3 a day for one
--                                email address and 30 an hour from everyone
--                                signed out together (private.support_settings),
--                                a hidden field bots fill in, and the
--                                Cloudflare Turnstile check (below).
--   rpc/my_support_requests      the signed-in person's own requests and the
--                                replies (never who wrote them).
--   rpc/mod_support_queue        admins: every request; a moderator (not
--                                an admin): only requests of a topic other
--                                than `safety`, sent signed in by an account
--                                that is 18 or over (private.possibly_minor
--                                false), and none from someone who has
--                                blocked or reported the moderator (or whom
--                                they blocked) or deals with them (an
--                                application, a review or a chat between
--                                them) or whose message names them
--                                (private.support_visible; reply and done
--                                check the same, hint not_found). Every
--                                safety request, every request from someone
--                                who may be under 18 and every signed-out
--                                one goes to Gigvanta's admins only. A
--                                moderator whose account has any open
--                                restriction, is suspended or may be under
--                                18 is no moderator (private.is_moderator).
--                                Never the staff member's own request. Each
--                                row says whether the sender's account is
--                                suspended, with its email address for an
--                                admin (20261229000600).
--   rpc/mod_support_reply        a reply to a signed-in person: kept with the
--                                request, and an in-app notice (kind
--                                `support`, title "Reply from Gigvanta
--                                support", the reply as its body, linked to
--                                the request). Its email, in the account
--                                group, only says that a reply arrived. A
--                                signed-out person is
--                                refused with hint support_no_account: an
--                                admin answers by email from Gigvanta's
--                                shared support mailbox. At most 3 replies an
--                                hour and 5 a day to one request (hint
--                                support_reply_limit). A request marked done
--                                takes no reply until it is reopened (hint
--                                support_done). A suspended account can't
--                                sign in to read a reply: an adult's email
--                                carries the whole reply (title "Reply from
--                                Gigvanta support by email"), whatever their
--                                email choices; to an account that may be
--                                under 18 (an admin's reply: nobody else gets
--                                the request) it carries no text and says an
--                                admin will write to the account's address
--                                (title "Reply from Gigvanta support, an admin
--                                writes"), which the admin then does from the
--                                shared support mailbox. The result says
--                                which (by_email: full | admin_writes).
--   rpc/mod_support_done         marks a request done, or new again.
--
-- Each reply and done is listed in the moderators' log (rpc/mod_log) as action
-- `support`, target_kind `support`, decision reply | done | reopen, with the
-- topic and never the text; a moderator sees only the ones on a request they
-- may open (private.support_visible) or that they answered themselves. As
-- private.job_reviews (20261229000100_listing_review.sql), these rows live in
-- private.support_actions with ids from moderation_log's sequence, not in
-- moderation_log: a new action value in its check would stop
-- 20261222000000_admins.sql from running again.
--
-- The bot check for signed-out requests. Postgres can't ask Cloudflare while
-- the request waits, so:
--   * with the Vault secret gigvanta_turnstile_secret (the Turnstile secret
--     key, the one Supabase Auth's captcha uses) and pg_net, a request must
--     carry a token (else hint support_bot_check) and waits as bot_state
--     `pending`, out of sight of the staff. The minute job
--     (private.support_bot_run, cron `gigvanta-support`) sends the token to
--     Cloudflare's siteverify and reads the answer: `passed` shows the
--     request, `failed` keeps it hidden and deletes it a day later. No answer
--     within 10 minutes, or an error: `unchecked`.
--   * without the secret or pg_net: bot_state `unchecked`. The request is
--     shown, marked as not checked.
-- The token is cleared once it is sent.
--
-- Redefined from their newest bodies: public.mod_log
-- (20261229000100_listing_review.sql), private.email_group,
-- private.email_link, private.email_texts and private.email_compose
-- (20261229000100_listing_review.sql), private.email_candidates
-- (20261216000100_email_sending.sql) and public.export_my_data
-- (20261228000100_profile_visibility.sql), which now includes the person's own
-- support requests and their replies.
--
-- When the account that sent a request is deleted, its requests and their
-- replies are deleted with it (private.account_delete_reviews_and_support,
-- 20261229000600), except a safety request nobody has marked done yet: that
-- one stays, without the account (support_requests.user_id, on delete set
-- null), for admins only (private.support_visible), so deleting an account
-- never wipes an abuse report that no one has read. The minute job deletes
-- a request that failed the bot check a day later, a request marked done a
-- year after that, and forgets a signed-out sender's email address a year
-- after the request was sent. Safe to run twice.

-- -----------------------------------------------------------------------------
-- 1. Tables
-- -----------------------------------------------------------------------------

-- One row. The signed-out limits, the key that hashes network addresses
-- (never stored as they are), and where tokens are checked.
create table if not exists private.support_settings (
  id               boolean primary key default true check (id),
  anon_per_ip_hour int not null default 3 check (anon_per_ip_hour >= 0),
  anon_per_hour    int not null default 30 check (anon_per_hour >= 0),
  per_email_day    int not null default 3 check (per_email_day >= 0),
  ip_key           bytea not null default extensions.gen_random_bytes(32),
  siteverify_url   text not null default 'https://challenges.cloudflare.com/turnstile/v0/siteverify'
);

insert into private.support_settings (id) values (true) on conflict (id) do nothing;

-- A request. user_id: the signed-in sender (null once the account is
-- deleted: an open safety request stays, the rest go with the account,
-- 20261229000600). email: a signed-out sender's address.
create table if not exists private.support_requests (
  id             uuid primary key default gen_random_uuid(),
  created_at     timestamptz not null default now(),
  user_id        uuid references public.profiles (id) on delete set null,
  email          text check (char_length(email) <= 254),
  topic          text not null check (topic in ('account', 'privacy', 'safety', 'verification', 'other')),
  message        text not null check (char_length(message) between 20 and 4000),
  lang           text check (lang in ('cs', 'en')),
  state          text not null default 'new' check (state in ('new', 'done')),
  bot_state      text not null check (bot_state in ('signed_in', 'unchecked', 'pending', 'passed', 'failed')),
  bot_token      text check (char_length(bot_token) <= 2048),
  bot_request_id bigint,
  bot_posted_at  timestamptz,
  bot_checked_at timestamptz,
  ip_hash        text,
  done_at        timestamptz,
  done_by        uuid
);

-- A stack that ran an earlier version of this file had on delete cascade.
alter table private.support_requests drop constraint if exists support_requests_user_id_fkey;
alter table private.support_requests add constraint support_requests_user_id_fkey
  foreign key (user_id) references public.profiles (id) on delete set null;

create index if not exists support_requests_state_idx on private.support_requests (state, created_at);
create index if not exists support_requests_user_idx on private.support_requests (user_id);
create index if not exists support_requests_bot_idx on private.support_requests (bot_state) where bot_state = 'pending';

create table if not exists private.support_replies (
  id         uuid primary key default gen_random_uuid(),
  request_id uuid not null references private.support_requests (id) on delete cascade,
  staff_id   uuid not null,
  body       text not null check (char_length(body) between 1 and 4000),
  created_at timestamptz not null default now()
);

create index if not exists support_replies_request_idx on private.support_replies (request_id, created_at);

-- What staff did, for the log: no foreign keys (it outlives the request and
-- the account), never the text.
create table if not exists private.support_actions (
  id         bigint primary key default nextval('public.moderation_log_id_seq'::regclass),
  request_id uuid not null,
  staff_id   uuid not null,
  action     text not null check (action in ('reply', 'done', 'reopen')),
  topic      text not null,
  created_at timestamptz not null default now()
);

-- Signed-out requests counted for the limits (hashes only), kept 2 days.
create table if not exists private.support_anon_events (
  at         timestamptz not null default clock_timestamp(),
  ip_hash    text,
  email_hash text not null
);

create index if not exists support_anon_events_at_idx on private.support_anon_events (at);

alter table private.support_settings enable row level security;
alter table private.support_requests enable row level security;
alter table private.support_replies enable row level security;
alter table private.support_actions enable row level security;
alter table private.support_anon_events enable row level security;
revoke all on table private.support_settings, private.support_requests, private.support_replies,
  private.support_actions, private.support_anon_events from public, anon, authenticated;

-- The signed-in limit (private.rate_limit): new accounts, then established.
insert into private.rate_limits (kind, per, new_account, established) values
  ('support', interval '1 hour', 3,  5),
  ('support', interval '1 day',  5, 10)
on conflict (kind, per) do nothing;

-- -----------------------------------------------------------------------------
-- 2. Sending a request
-- -----------------------------------------------------------------------------

-- Whether signed-out requests are checked with Cloudflare: the Vault secret
-- and pg_net are there. Vault and pg_net are named only inside the body.
create or replace function private.support_turnstile_secret()
returns text
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_secret text;
begin
  if to_regclass('vault.decrypted_secrets') is null then return null; end if;
  if not exists (select 1 from pg_catalog.pg_proc f join pg_catalog.pg_namespace n on n.oid = f.pronamespace
                  where n.nspname = 'net' and f.proname = 'http_post') then
    return null;
  end if;
  select s.decrypted_secret into v_secret from vault.decrypted_secrets s where s.name = 'gigvanta_turnstile_secret';
  return nullif(btrim(coalesce(v_secret, '')), '');
end;
$$;

-- The sender's network address as the API gateway passed it on, or null.
create or replace function private.support_client_ip()
returns text
language plpgsql stable
set search_path = ''
as $$
declare
  v_h json;
begin
  begin
    v_h := nullif(current_setting('request.headers', true), '')::json;
  exception when others then
    return null;
  end;
  if v_h is null then return null; end if;
  return coalesce(nullif(btrim(v_h ->> 'cf-connecting-ip'), ''),
                  nullif(btrim(split_part(coalesce(v_h ->> 'x-forwarded-for', ''), ',', 1)), ''),
                  nullif(btrim(v_h ->> 'x-real-ip'), ''));
end;
$$;

-- p_topic: account | privacy | safety | verification | other. p_email: a
-- signed-out sender's address (ignored when signed in). p_captcha: the
-- Turnstile token. p_website: the hidden field; a bot that fills it in is
-- answered as if sent, and nothing is kept.
-- Returns {ok: true} and, signed in, the request's id.
create or replace function public.submit_support_request(p_topic text, p_message text, p_email text default null,
                                                         p_captcha text default null, p_lang text default null,
                                                         p_website text default null)
returns jsonb
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me     uuid := auth.uid();
  v_msg    text := btrim(coalesce(p_message, ''));
  v_email  text := lower(btrim(coalesce(p_email, '')));
  v_lang   text := case when p_lang in ('cs', 'en') then p_lang end;
  v_token  text := nullif(btrim(coalesce(p_captcha, '')), '');
  v_set    private.support_settings;
  v_ip     text;
  v_ip_h   text;
  v_mail_h text;
  v_bot    text;
  v_id     uuid;
begin
  if p_topic is null or p_topic not in ('account', 'privacy', 'safety', 'verification', 'other') then
    raise exception 'choose what your question is about' using errcode = '22023', hint = 'support_topic';
  end if;
  if char_length(v_msg) < 20 then
    raise exception 'write at least 20 characters, so we know how to help' using errcode = '22023',
      hint = 'support_message_short';
  end if;
  if char_length(v_msg) > 4000 then
    raise exception 'the message is at most 4000 characters' using errcode = '22023', hint = 'support_message_long';
  end if;

  if v_me is not null then
    perform private.rate_limit('support');
    insert into private.support_requests (user_id, topic, message, lang, bot_state)
    values (v_me, p_topic, v_msg, v_lang, 'signed_in')
    returning id into v_id;
    return jsonb_build_object('ok', true, 'id', v_id);
  end if;

  -- Signed out.
  if v_email = '' or char_length(v_email) > 254 or v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    raise exception 'give an email address we can answer to' using errcode = '22023', hint = 'support_email';
  end if;
  if nullif(btrim(coalesce(p_website, '')), '') is not null then
    return jsonb_build_object('ok', true);
  end if;

  select * into v_set from private.support_settings s where s.id;
  v_ip := private.support_client_ip();
  v_ip_h := case when v_ip is not null
                 then encode(extensions.hmac(convert_to(v_ip, 'UTF8'), v_set.ip_key, 'sha256'), 'hex') end;
  v_mail_h := encode(extensions.hmac(convert_to(v_email, 'UTF8'), v_set.ip_key, 'sha256'), 'hex');

  -- One signed-out request at a time, so the counts hold.
  perform pg_advisory_xact_lock(hashtextextended('gigvanta:support:anon', 0));
  if (select count(*) from private.support_anon_events e where e.at > clock_timestamp() - interval '1 hour')
       >= v_set.anon_per_hour
     or (v_ip_h is not null
         and (select count(*) from private.support_anon_events e
               where e.ip_hash = v_ip_h and e.at > clock_timestamp() - interval '1 hour') >= v_set.anon_per_ip_hour)
     or (select count(*) from private.support_anon_events e
          where e.email_hash = v_mail_h and e.at > clock_timestamp() - interval '1 day') >= v_set.per_email_day then
    raise exception using errcode = 'PT429', hint = 'rate_limit', detail = 'support',
      message = 'You''re sending a lot in a short time. Wait a little and it will go through.';
  end if;

  if private.support_turnstile_secret() is not null then
    if v_token is null or char_length(v_token) > 2048 then
      raise exception 'finish the check that you''re not a bot' using errcode = '22023', hint = 'support_bot_check';
    end if;
    v_bot := 'pending';
  else
    v_bot := 'unchecked';
    v_token := null;
  end if;

  insert into private.support_anon_events (ip_hash, email_hash) values (v_ip_h, v_mail_h);
  delete from private.support_anon_events e where e.at < clock_timestamp() - interval '2 days';

  insert into private.support_requests (email, topic, message, lang, bot_state, bot_token, ip_hash)
  values (v_email, p_topic, v_msg, v_lang, v_bot, v_token, v_ip_h);
  return jsonb_build_object('ok', true);
end;
$$;

-- The signed-in person's own requests, newest first, with the replies
-- (oldest first, without who wrote them).
create or replace function public.my_support_requests()
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_me uuid := auth.uid();
begin
  if v_me is null then
    raise exception 'sign in first' using errcode = '42501';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', r.id, 'created_at', r.created_at, 'topic', r.topic, 'message', r.message, 'state', r.state,
             'replies', coalesce((select jsonb_agg(jsonb_build_object('body', x.body, 'created_at', x.created_at)
                                                   order by x.created_at, x.id)
                                    from private.support_replies x where x.request_id = r.id), '[]'::jsonb))
             order by r.created_at desc, r.id)
      from (select * from private.support_requests q where q.user_id = v_me
             order by q.created_at desc limit 50) r), '[]'::jsonb);
end;
$$;

-- -----------------------------------------------------------------------------
-- 3. The bot check, every minute
-- -----------------------------------------------------------------------------

-- Reads Cloudflare's answers (pg_net keeps them in net._http_response), then
-- sends the tokens still waiting. Without the secret or pg_net, a waiting
-- request becomes `unchecked`. Deletes the requests that failed more than a
-- day ago and those marked done more than a year ago (their replies with
-- them), forgets a signed-out sender's email address a year after the
-- request, and hashed network addresses after two days. Returns
-- {checked, sent}.
create or replace function private.support_bot_run(p_now timestamptz default now())
returns jsonb
language plpgsql volatile
set search_path = ''
as $$
declare
  v_set     private.support_settings;
  v_secret  text := private.support_turnstile_secret();
  v_req     record;
  v_resp    record;
  v_body    jsonb;
  v_id      bigint;
  v_checked int := 0;
  v_sent    int := 0;
begin
  select * into v_set from private.support_settings s where s.id;

  for v_req in select r.id, r.bot_request_id, r.bot_posted_at from private.support_requests r
                where r.bot_state = 'pending' and r.bot_request_id is not null loop
    select x.status_code, x.content into v_resp from net._http_response x where x.id = v_req.bot_request_id;
    if not found then
      if p_now - v_req.bot_posted_at >= interval '10 minutes' then
        update private.support_requests r
           set bot_state = 'unchecked', bot_request_id = null, bot_checked_at = p_now
         where r.id = v_req.id;
        v_checked := v_checked + 1;
      end if;
      continue;
    end if;
    v_body := private.email_json(v_resp.content);
    update private.support_requests r
       set bot_state = case when v_resp.status_code between 200 and 299 and jsonb_typeof(v_body -> 'success') = 'boolean'
                            then case when (v_body ->> 'success')::boolean then 'passed' else 'failed' end
                            else 'unchecked' end,
           bot_request_id = null, bot_checked_at = p_now
     where r.id = v_req.id;
    v_checked := v_checked + 1;
  end loop;

  if v_secret is null then
    update private.support_requests r
       set bot_state = 'unchecked', bot_token = null, bot_checked_at = p_now
     where r.bot_state = 'pending' and r.bot_request_id is null;
  else
    for v_req in select r.id, r.bot_token from private.support_requests r
                  where r.bot_state = 'pending' and r.bot_request_id is null
                  order by r.created_at limit 50 loop
      if v_req.bot_token is null then
        update private.support_requests r set bot_state = 'unchecked', bot_checked_at = p_now where r.id = v_req.id;
        continue;
      end if;
      v_id := net.http_post(
        url := v_set.siteverify_url,
        body := jsonb_build_object('secret', v_secret, 'response', v_req.bot_token),
        headers := jsonb_build_object('Content-Type', 'application/json'),
        timeout_milliseconds := 5000);
      update private.support_requests r
         set bot_request_id = v_id, bot_posted_at = p_now, bot_token = null
       where r.id = v_req.id;
      v_sent := v_sent + 1;
    end loop;
  end if;

  delete from private.support_requests r where r.bot_state = 'failed' and r.created_at < p_now - interval '1 day';
  -- Done a year ago: gone (the privacy page says so); the log keeps only
  -- the topic (private.support_actions).
  delete from private.support_requests r where r.state = 'done' and r.done_at < p_now - interval '1 year';
  update private.support_requests r set email = null
   where r.email is not null and r.created_at < p_now - interval '1 year';
  -- The hashed network addresses go after two days (the privacy page says so).
  update private.support_requests r set ip_hash = null
   where r.ip_hash is not null and r.created_at < p_now - interval '2 days';
  delete from private.support_anon_events e where e.at < p_now - interval '2 days';
  -- A deleted job's review keeps its title and reason only while the job was
  -- reported (private.jobs_before_delete, 20261229000600), and for a year.
  update private.job_reviews r set title = null, reason = null
   where (r.title is not null or r.reason is not null)
     and r.decided_at < p_now - interval '1 year'
     and not exists (select 1 from public.jobs j where j.id = r.job_id);
  return jsonb_build_object('checked', v_checked, 'sent', v_sent);
end;
$$;

-- -----------------------------------------------------------------------------
-- 4. Staff: the queue, replies, done
-- -----------------------------------------------------------------------------

-- A folded name word without its final vowel when it has 3 or more letters
-- ("petr" stays, "petra" and "jana" lose the a, "slunce" the e), so that
-- support_names_staff can add a Czech case ending ("petrem", "janou",
-- "slunci").
create or replace function private.support_name_stem(p_word text)
returns text
language sql immutable
set search_path = ''
as $$
  select case when char_length(p_word) >= 3 and p_word ~ '[aeiouy]$' then left(p_word, -1) else p_word end;
$$;

-- Whether the message p_message names staff member p_me: their full name
-- (private_details; else their display name without its place, "Tomáš z
-- Prahy" is Tomáš) as first and last name next to each other, either way
-- round, with Czech case endings on both ("Petr Dvořák", "Petra Dvořáka",
-- "Petrem Dvořákem", "Petrovi Dvořákovi", "Dvořáka Petra": a final vowel of
-- a name of 3 or more letters is dropped, then up to 3 letters may follow),
-- or their company's whole name without its legal form, each word with the
-- same endings ("Kavárna Slunce s.r.o." is named by "kavárna Slunce" and "v
-- kavárně Slunce"). Accents and case aside. A single word ("Petr", "Prahy",
-- "Moderátor") never counts: a common name or place would hide a teen's
-- request from every moderator.
create or replace function private.support_names_staff(p_me uuid, p_message text)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  with msg as (
    select ' ' || btrim(regexp_replace(private.fold(coalesce(p_message, '')), '[^[:alnum:]]+', ' ', 'g')) || ' ' as t),
  person as (
    select w, cardinality(w) as n,
           private.support_name_stem(w[1]) as first_stem,
           private.support_name_stem(w[cardinality(w)]) as stem
      from (select regexp_split_to_array(btrim(regexp_replace(private.fold(x.name), '[^[:alnum:]]+', ' ', 'g')), ' ') as w
              from (select coalesce(nullif(btrim(d.full_name), ''),
                                    regexp_replace(mp.display_name, '[[:space:]]+(z|ze|from)[[:space:]].*$', '', 'i')) as name
                      from public.profiles mp
                      left join public.private_details d on d.user_id = mp.id
                     where mp.id = p_me) x) y),
  company as (
    select c, (select string_agg(private.support_name_stem(cw) || '[[:alpha:]]{0,3}', ' ' order by i)
                 from unnest(regexp_split_to_array(c, ' ')) with ordinality as u(cw, i)) as pattern
      from (select btrim(regexp_replace(btrim(regexp_replace(private.fold(v.company_name), '[^[:alnum:]]+', ' ', 'g')),
                                        '( (s r o|spol|a s|k s|v o s|z s|o p s|z u|se|ltd|inc|gmbh))+$', '')) as c
              from public.employer_verifications v
             where v.user_id = p_me) z)
  select exists (select 1 from person, msg
                  where person.n >= 2 and char_length(person.w[1]) >= 2 and char_length(person.stem) >= 2
                    and (msg.t ~ (' ' || person.first_stem || '[[:alpha:]]{0,3} ' || person.stem || '[[:alpha:]]{0,3} ')
                         or msg.t ~ (' ' || person.stem || '[[:alpha:]]{0,3} ' || person.first_stem || '[[:alpha:]]{0,3} ')))
      or exists (select 1 from company, msg
                  where char_length(company.c) >= 3
                    and msg.t ~ (' ' || company.pattern || ' '));
$$;

-- Whether moderator p_me and p_user are too close for p_me to decide about
-- p_user: either has blocked the other, either has reported the other (their
-- account, or a job, post, comment, message or review of theirs), or they
-- deal with each other (an application between them either way, a review,
-- or a chat between them: private.in_contact and public.conversations).
-- private.support_visible, the listing review and the verification
-- decisions leave such cases to another moderator (20261229000600).
create or replace function private.mod_conflict(p_me uuid, p_user uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select p_me is not null and p_user is not null
     and (exists (select 1 from public.blocked_users b
                   where not b.deleted
                     and ((b.blocker_id = p_user and b.blocked_id = p_me)
                          or (b.blocker_id = p_me and b.blocked_id = p_user)))
          -- A report either way: p_user reported p_me (their account or
          -- content), or p_me reported p_user.
          or exists (select 1 from public.reports r
                      where (r.reporter_id = p_user
                             and ((r.target_kind = 'user' and r.target_id = p_me)
                                  or coalesce(private.report_target_owner(r.target_kind, r.target_id) = p_me, false)))
                         or (r.reporter_id = p_me
                             and ((r.target_kind = 'user' and r.target_id = p_user)
                                  or coalesce(private.report_target_owner(r.target_kind, r.target_id) = p_user, false))))
          -- An application either way, a review, or a chat (whoever wrote
          -- in it). A teen's safety request is often about their employer.
          or private.in_contact(p_me, p_user)
          or exists (select 1 from public.conversations c
                      where c.user_a = least(p_me, p_user)
                        and c.user_b = greatest(p_me, p_user)));
$$;

-- An earlier version of this file had private.staff_restricted: a
-- restriction now takes away moderator rights whatever made it
-- (private.is_moderator, 20261229000600).
drop function if exists private.staff_restricted(uuid);

-- The person a moderation_log row is about: the account for a verification
-- or a user decision, else the owner of the job, post, comment, message or
-- review (private.report_target_owner, which falls back on the report's copy
-- for a deleted item).
create or replace function private.log_row_person(p_kind text, p_target uuid)
returns uuid
language sql stable security definer
set search_path = ''
as $$
  select case
    when p_kind in ('verification', 'user') then p_target
    when p_kind in ('job', 'post', 'comment', 'message', 'review') then private.report_target_owner(p_kind, p_target)
  end;
$$;

-- Whether staff member p_me may open a request from p_user. An admin: any
-- but their own, and none that is waiting for or failed the bot check. A
-- moderator who isn't an admin (private.is_moderator: no open restriction of
-- any kind, not suspended, not possibly under 18) only one that is not about
-- safety, sent signed in (p_user) by an account that is 18 or over
-- (private.possibly_minor false), never one whose sender has blocked them or
-- been blocked by them, or has reported them (their account, or a job,
-- post, comment, message or review of theirs), nor one from anyone they deal
-- with (an application between them either way, a review, or a chat between
-- them: private.mod_conflict), nor one whose message (p_message) names them
-- (private.support_names_staff). So every safety request, every request of
-- someone who may be under 18 and every signed-out request goes to
-- Gigvanta's admins only: a safety request is often about the very person
-- who would read it, a teen can't see who answered them, and a signed-out
-- sender's age is unknown (the address may be a teen's) while the reply
-- goes by email, outside the rules for contact with people under 18. So
-- does a request of an account that was since deleted (p_bot 'signed_in'
-- without p_user): an open safety request stays when its account is
-- deleted (20261229000600). For an admin, a signed-out request's sender is
-- the account with its email address (p_email), if there is one: never
-- their own. The 4-, 5-, 6- and 7-argument versions of earlier versions of
-- this file are replaced.
drop function if exists private.support_visible(uuid, text, uuid, text);
drop function if exists private.support_visible(uuid, text, uuid, text, text);
drop function if exists private.support_visible(uuid, text, uuid, text, text, text, timestamptz);
create or replace function private.support_visible(p_me uuid, p_topic text, p_user uuid, p_bot text,
                                                   p_message text default null, p_email text default null)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select private.is_moderator(p_me)
     and p_user is distinct from p_me
     and s.sender is distinct from p_me
     and p_bot in ('signed_in', 'passed', 'unchecked')
     and (private.is_admin(p_me)
          or (p_topic <> 'safety'
              and p_user is not null
              and not private.possibly_minor(p_user)
              -- Not one from anyone blocked either way, who reported them
              -- or whom they deal with (private.mod_conflict).
              and not private.mod_conflict(p_me, p_user)
              -- Nor a request that names them.
              and not private.support_names_staff(p_me, p_message)))
    from (select coalesce(p_user,
                          (select u.id from auth.users u
                            where p_email is not null and lower(u.email) = lower(btrim(p_email))
                            order by u.created_at limit 1)) as sender) s;
$$;

-- p_state 'new' (oldest first) or 'done' (newest first), 200 at most.
create or replace function public.mod_support_queue(p_state text default 'new')
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_me    uuid := auth.uid();
  v_state text := case when p_state = 'done' then 'done' else 'new' end;
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', r.id, 'created_at', r.created_at, 'topic', r.topic, 'message', r.message, 'lang', r.lang,
             'state', r.state, 'done_at', r.done_at, 'bot_state', r.bot_state,
             'user_id', r.user_id, 'display_name', p.display_name, 'role', p.role,
             'account_created_at', p.created_at,
             -- A signed-out sender's address, for an admin to answer by email.
             'email', case when r.user_id is null then r.email end,
             'signed_in', r.bot_state = 'signed_in',
             'replies', coalesce((select jsonb_agg(jsonb_build_object('body', x.body, 'created_at', x.created_at,
                                                                      'staff_name', sp.display_name)
                                                   order by x.created_at, x.id)
                                    from private.support_replies x
                                    left join public.profiles sp on sp.id = x.staff_id
                                   where x.request_id = r.id), '[]'::jsonb))
             order by case when v_state = 'new' then extract(epoch from r.created_at)
                           else -extract(epoch from coalesce(r.done_at, r.created_at)) end, r.id)
      from (select * from private.support_requests q
             where q.state = v_state
               and private.support_visible(v_me, q.topic, q.user_id, q.bot_state, q.message, q.email)
             order by case when v_state = 'new' then extract(epoch from q.created_at)
                           else -extract(epoch from coalesce(q.done_at, q.created_at)) end, q.id
             limit 200) r
      left join public.profiles p on p.id = r.user_id), '[]'::jsonb);
end;
$$;

create or replace function public.mod_support_reply(p_request uuid, p_body text)
returns jsonb
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me    uuid := auth.uid();
  v_req   private.support_requests;
  v_body  text := btrim(coalesce(p_body, ''));
  v_title text := 'Reply from Gigvanta support';
  v_mail  text;
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  select * into v_req from private.support_requests r where r.id = p_request for update;
  if found and v_req.user_id = v_me then
    raise exception 'you can''t answer your own request' using errcode = '42501', hint = 'own_case';
  end if;
  if not found or not private.support_visible(v_me, v_req.topic, v_req.user_id, v_req.bot_state, v_req.message,
                                                    v_req.email) then
    raise exception 'no such request' using errcode = '22023', hint = 'not_found';
  end if;
  if v_body = '' then
    raise exception 'write the reply first' using errcode = '22023', hint = 'support_reply_empty';
  end if;
  if char_length(v_body) > 4000 then
    raise exception 'the reply is at most 4000 characters' using errcode = '22023', hint = 'support_message_long';
  end if;
  if v_req.user_id is null then
    raise exception 'this request came without an account: an admin answers it by email'
      using errcode = '22023', hint = 'support_no_account';
  end if;
  -- A request marked done takes no more replies: reopen it first
  -- (mod_support_done(p_request, false), which is logged).
  if v_req.state = 'done' then
    raise exception 'this request is marked done: reopen it before you reply'
      using errcode = '22023', hint = 'support_done';
  end if;
  -- A few replies an hour, and a day, to one request, from all staff together.
  if (select count(*) from private.support_replies x
       where x.request_id = p_request and x.created_at > now() - interval '1 hour') >= 3 then
    raise exception 'this request had 3 replies in the last hour: wait before you write again'
      using errcode = 'PT429', hint = 'support_reply_limit';
  end if;
  if (select count(*) from private.support_replies x
       where x.request_id = p_request and x.created_at > now() - interval '1 day') >= 5 then
    raise exception 'this request had 5 replies in the last day: wait before you write again'
      using errcode = 'PT429', hint = 'support_reply_limit';
  end if;
  -- A suspended account can't sign in to read the reply: an adult gets it
  -- whole by email; someone who may be under 18 (only admins get their
  -- requests, private.support_visible) gets an email without any text that
  -- says an admin will write to their address, which the admin then does.
  if private.is_suspended(v_req.user_id) then
    if private.possibly_minor(v_req.user_id) then
      v_title := 'Reply from Gigvanta support, an admin writes';
      v_mail := 'admin_writes';
    else
      v_title := 'Reply from Gigvanta support by email';
      v_mail := 'full';
    end if;
  end if;

  insert into private.support_replies (request_id, staff_id, body) values (p_request, v_me, v_body);
  insert into private.support_actions (request_id, staff_id, action, topic) values (p_request, v_me, 'reply', v_req.topic);
  perform private.notify(v_req.user_id, 'support', v_title, v_body, p_request);
  return jsonb_build_object('id', p_request, 'replied', true, 'by_email', v_mail);
end;
$$;

-- p_done true: done; false: new again.
create or replace function public.mod_support_done(p_request uuid, p_done boolean default true)
returns jsonb
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me  uuid := auth.uid();
  v_req private.support_requests;
  v_to  text := case when coalesce(p_done, true) then 'done' else 'new' end;
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  select * into v_req from private.support_requests r where r.id = p_request for update;
  if found and v_req.user_id = v_me then
    raise exception 'you can''t close your own request' using errcode = '42501', hint = 'own_case';
  end if;
  if not found or not private.support_visible(v_me, v_req.topic, v_req.user_id, v_req.bot_state, v_req.message,
                                                    v_req.email) then
    raise exception 'no such request' using errcode = '22023', hint = 'not_found';
  end if;
  if v_req.state = v_to then
    return jsonb_build_object('id', p_request, 'state', v_to);
  end if;
  update private.support_requests r
     set state = v_to,
         done_at = case when v_to = 'done' then now() end,
         done_by = case when v_to = 'done' then v_me end
   where r.id = p_request;
  insert into private.support_actions (request_id, staff_id, action, topic)
  values (p_request, v_me, case when v_to = 'done' then 'done' else 'reopen' end, v_req.topic);
  return jsonb_build_object('id', p_request, 'state', v_to);
end;
$$;

-- As in 20261229000100_listing_review.sql (main's rows without those about
-- the moderator, 20261228000600_abuse_followups.sql, and the listing
-- decisions), with the support actions (private.support_actions) as rows of
-- action `support`, target_kind `support`, decision reply | done | reopen and
-- the topic in details ({"topic": ...}); a moderator sees only the ones on
-- a request they may open themselves (private.support_visible: no safety
-- request, none of someone who may be under 18, not one they sent, one about
-- them or one from someone they deal with) or answered themselves; one on a request since deleted, admins only. A
-- listing decision's details also say whether the job is gone ("deleted":
-- the page shows "Deleted job" once its title went with it,
-- private.jobs_before_delete).
-- As in 20261229000100_listing_review.sql; a moderator too close to the
-- person (private.mod_conflict) doesn't get the rows about them: a listing
-- decision on their job (its title and reason), a verification decision on
-- them, or a decision on their account or an item of theirs
-- (private.log_row_person; for a review, its subject too). An admin's log
-- keeps every row.
-- As in 20261228000600_abuse_followups.sql; nor, for a moderator, a
-- verification row (a decision, its note, an ID opened) about someone who
-- may be under 18 or hasn't confirmed being 18 or over (private.possibly_minor,
-- private.employer_unconfirmed), nor a listing decision on such an
-- employer's job: the same people public.mod_verification_queue,
-- public.mod_decide_verification and public.mod_open_document keep from
-- them. An admin's log keeps these too.
create or replace function public.mod_log(p_limit int default 50)
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_me    uuid := auth.uid();
  v_n     int := greatest(1, least(coalesce(p_limit, 50), 200));
  v_admin boolean;
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  v_admin := private.is_admin(v_me);
  return coalesce((
    select jsonb_agg(to_jsonb(l) || jsonb_build_object('moderator_name', p.display_name) order by l.id desc)
      from (select * from (
              (select ml.id, ml.moderator_id, ml.action, ml.target_kind, ml.target_id, ml.decision, ml.note,
                      ml.created_at, ml.details
                 from public.moderation_log ml
                where v_admin
                   or (not private.log_row_about(ml.target_kind, ml.target_id, v_me)
                       and not coalesce(private.mod_conflict(v_me, private.log_row_person(ml.target_kind, ml.target_id)),
                                        false)
                       and not (ml.target_kind = 'review'
                                and coalesce(private.mod_conflict(v_me, private.review_subject(ml.target_id)), false))
                       and not (ml.target_kind = 'verification'
                                and (coalesce(private.possibly_minor(ml.target_id), true)
                                     or coalesce(private.employer_unconfirmed(ml.target_id), true))))
                order by ml.id desc
                limit v_n)
              union all
              (select r.id, r.decided_by, 'listing', 'job', r.job_id, r.decision, r.reason, r.decided_at,
                      jsonb_build_object('title', r.title,
                                         'deleted', not exists (select 1 from public.jobs j where j.id = r.job_id))
                 from private.job_reviews r
                where v_admin
                   or (not exists (select 1 from public.jobs j where j.id = r.job_id and j.employer_id = v_me)
                       and not coalesce(private.mod_conflict(v_me, coalesce(r.employer_id,
                                                                            (select j.employer_id from public.jobs j
                                                                              where j.id = r.job_id))), false)
                       and not coalesce(private.employer_unconfirmed(coalesce(r.employer_id,
                                                                              (select j.employer_id from public.jobs j
                                                                                where j.id = r.job_id))), false))
                order by r.id desc
                limit v_n)
              union all
              (select a.id, a.staff_id, 'support', 'support', a.request_id, a.action, null::text, a.created_at,
                      jsonb_build_object('topic', a.topic)
                 from private.support_actions a
                 left join private.support_requests q on q.id = a.request_id
                where v_admin
                   or (q.id is not null
                       and (a.staff_id = v_me
                            or private.support_visible(v_me, q.topic, q.user_id, q.bot_state, q.message, q.email)))
                order by a.id desc
                limit v_n)) u
             order by u.id desc
             limit v_n) l
      left join public.profiles p on p.id = l.moderator_id), '[]'::jsonb);
end;
$$;

-- -----------------------------------------------------------------------------
-- 5. The data download includes the person's own requests
-- -----------------------------------------------------------------------------

-- As in 20261228000100_profile_visibility.sql; support_requests at the end: the
-- person's own requests and the replies (never who wrote them, nor the
-- bot-check fields).
create or replace function public.export_my_data()
returns jsonb
language plpgsql stable security definer
set search_path = ''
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
    -- Not the ones hidden after reports or removed by a moderator.
    'reviews_received', coalesce((select jsonb_agg(to_jsonb(r) order by r.created_at)
                                    from public.reviews r
                                   where r.target_id = v_uid and not r.hidden and not r.deleted), '[]'),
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
                                 from public.notifications n where n.user_id = v_uid), '[]'),
    -- The deciding moderator stays private, as on the row itself.
    'verification', (select to_jsonb(v) - 'decided_by'
                       from public.employer_verifications v where v.user_id = v_uid),
    -- No row means every group is on.
    'email_settings', coalesce((select jsonb_build_object('applications', s.applications, 'messages', s.messages,
                                                          'account', s.account, 'updated_at', s.updated_at)
                                  from public.email_settings s where s.user_id = v_uid),
                               jsonb_build_object('applications', 'on', 'messages', 'on',
                                                  'account', 'on', 'updated_at', null)),
    -- What is kept about each email: never its address, subject or content.
    'emails', coalesce((select jsonb_agg(jsonb_build_object('group', e.grp, 'item_count', e.item_count,
                                                            'state', e.state, 'created_at', e.created_at,
                                                            'sent_at', e.sent_at)
                                         order by e.created_at)
                          from private.emails e where e.user_id = v_uid), '[]'),
    'saved_searches', coalesce((select jsonb_agg(to_jsonb(s) order by s.created_at, s.id)
                                  from public.saved_searches s where s.user_id = v_uid), '[]'),
    -- The profile text a restriction holds until it is lifted.
    'profile_text_held', (select to_jsonb(h) - 'user_id' from private.restricted_profile_text h
                           where h.user_id = v_uid),
    -- Support requests sent while signed in, with the replies (not who wrote them).
    'support_requests', coalesce((select jsonb_agg(jsonb_build_object(
                                           'id', r.id, 'created_at', r.created_at, 'topic', r.topic,
                                           'message', r.message, 'lang', r.lang, 'state', r.state,
                                           'done_at', r.done_at,
                                           'replies', coalesce((select jsonb_agg(jsonb_build_object(
                                                                         'body', x.body, 'created_at', x.created_at)
                                                                       order by x.created_at, x.id)
                                                                  from private.support_replies x
                                                                 where x.request_id = r.id), '[]'::jsonb))
                                         order by r.created_at, r.id)
                                    from private.support_requests r where r.user_id = v_uid), '[]'));
end;
$$;

-- -----------------------------------------------------------------------------
-- 6. The email: "Reply from Gigvanta support"
-- -----------------------------------------------------------------------------

-- In the account group, linked to the support page. It says only that a
-- reply arrived, never its text, except to a suspended adult, who can't
-- sign in to read it: their email carries the whole reply. To a suspended
-- account that may be under 18 it carries no text and says an admin will
-- write to their address. Those two go whatever the person's email choices:
-- they asked, and have no other way to read it.

-- As in 20261229000100_listing_review.sql, with "Reply from Gigvanta
-- support" and, to a suspended account, "Reply from Gigvanta support by
-- email" and "Reply from Gigvanta support, an admin writes" (kind support)
-- in the account group.
create or replace function private.email_group(p_kind text, p_title text)
returns text
language sql immutable
set search_path = ''
as $$
  select case
    when p_kind = 'application' and p_title = 'New application' then 'applications'
    when p_kind = 'application_status'
         and p_title in ('Application accepted', 'Application rejected', 'Place cancelled', 'Application closed')
      then 'applications'
    when p_kind = 'job_removed' and p_title in ('Job removed', 'Job removed by a moderator') then 'applications'
    when p_kind = 'message' then 'messages'
    when p_kind = 'verification'
         and p_title in ('Verification approved', 'Verification not approved', 'Verification request expired')
      then 'account'
    when p_kind = 'account_restricted' then 'account'
    when p_kind = 'job_hidden' and p_title = 'Job hidden after reports' then 'account'
    when p_kind = 'moderation'
         and p_title in ('Job edited by a moderator', 'Job removed by a moderator', 'Post removed by a moderator',
                         'Comment removed by a moderator')
      then 'account'
    when p_kind = 'listing_review' and p_title in ('Listing approved', 'Listing not approved') then 'account'
    when p_kind = 'support'
         and p_title in ('Reply from Gigvanta support', 'Reply from Gigvanta support by email',
                         'Reply from Gigvanta support, an admin writes')
      then 'account'
  end;
$$;

revoke all on function private.email_group(text, text) from public, anon, authenticated;

-- As in 20261229000100_listing_review.sql; a support reply links to the
-- support page.
create or replace function private.email_link(p_kind text, p_title text, p_link_id uuid)
returns text
language sql immutable
set search_path = ''
as $$
  select case
    when p_kind = 'application' and p_link_id is not null then '#/my-jobs/' || p_link_id
    when p_kind = 'application_status' and p_link_id is not null then '#/job/' || p_link_id
    when p_kind = 'job_hidden' and p_link_id is not null
      then case when p_title = 'Job hidden after reports' then '#/my-jobs/' else '#/job/' end || p_link_id
    when p_kind = 'job_removed' then '#/applications'
    when p_kind = 'message' then '#/messages' || coalesce('/' || p_link_id, '')
    when p_kind = 'verification' then '#/verification'
    when p_kind = 'moderation' and p_title = 'Job edited by a moderator'
      then '#/my-jobs' || coalesce('/' || p_link_id, '')
    when p_kind = 'moderation' and p_title = 'Job removed by a moderator' then '#/my-jobs'
    when p_kind = 'moderation' and p_title = 'Post removed by a moderator' then '#/community'
    when p_kind = 'moderation' and p_title = 'Comment removed by a moderator'
      then '#/community' || coalesce('/' || p_link_id, '')
    when p_kind = 'listing_review' then '#/my-jobs' || coalesce('/' || p_link_id, '')
    when p_kind = 'support' then '#/support'
    else '#/notifications'
  end;
$$;

revoke all on function private.email_link(text, text, uuid) from public, anon, authenticated;

-- As in 20261216000100_email_sending.sql; a support reply to a suspended
-- account ("Reply from Gigvanta support by email", "Reply from Gigvanta
-- support, an admin writes") goes even when the person turned account emails
-- off: they can't sign in to read it or to change the choice.
create or replace function private.email_candidates(p_now timestamptz)
returns table(notification_id uuid, user_id uuid, grp text, created_at timestamptz)
language sql stable
set search_path = ''
as $$
  select n.id, n.user_id, g.grp, n.created_at
    from private.email_config c
    join public.notifications n
      on not n.read
     and n.created_at > c.sending_since
     and n.created_at > p_now - interval '3 days'
     and n.created_at <= p_now
   cross join lateral (select private.email_group(n.kind, n.title) as grp) g
   where c.id
     and g.grp is not null
     and not exists (select 1 from private.email_items i where i.notification_id = n.id)
     and (not exists (select 1 from public.email_settings s
                       where s.user_id = n.user_id
                         and case g.grp when 'applications' then s.applications
                                        when 'messages' then s.messages
                                        else s.account end = 'off')
          or (n.kind = 'support'
              and n.title in ('Reply from Gigvanta support by email', 'Reply from Gigvanta support, an admin writes')))
     and coalesce(not public.is_blocked(n.user_id,
                                        private.email_sender(n.kind, n.actor_id, n.link_id, n.user_id)), true)
     and (n.kind <> 'message' or n.link_id is null
          or (exists (select 1 from public.conversations cv where cv.id = n.link_id)
              and not exists (select 1
                                from public.notifications m
                                join private.email_items i on i.notification_id = m.id
                                join private.emails e on e.id = i.email_id
                               where m.user_id = n.user_id
                                 and m.kind = 'message'
                                 and m.link_id = n.link_id
                                 and not m.read
                                 and e.state in ('sending', 'sent'))))
     and private.email_address(n.user_id) is not null;
$$;

revoke all on function private.email_candidates(timestamptz) from public, anon, authenticated;

-- As in 20261229000100_listing_review.sql, with the support lines, their
-- subjects and tag.support. Only line.supportReplyText carries the reply
-- ({reply}): to a suspended adult, who can't sign in to read it.
create or replace function private.email_texts()
returns jsonb
language sql immutable
set search_path = ''
as $fn$
  select $texts${
  "subject.application": {"cs": "Nová přihláška na Gigvantě", "en": "New application"},
  "subject.accepted": {"cs": "Vaše přihláška byla přijata", "en": "Your application was accepted"},
  "subject.rejected": {"cs": "Vaše přihláška nebyla přijata", "en": "Your application wasn't accepted"},
  "subject.cancelled": {"cs": "Vaše místo bylo zrušeno", "en": "Your place was cancelled"},
  "subject.closed": {"cs": "Vaše přihláška byla uzavřena", "en": "Your application was closed"},
  "subject.message": {"cs": "Máte novou zprávu na Gigvantě", "en": "You have a new message"},
  "subject.verification": {"cs": "K vašemu ověření na Gigvantě", "en": "About your verification"},
  "subject.restricted": {"cs": "K vašemu účtu na Gigvantě", "en": "About your Gigvanta account"},
  "subject.jobHidden": {"cs": "Vaše nabídka je pozastavená po nahlášení", "en": "Your job is on hold after reports"},
  "subject.jobEditedByModerator": {"cs": "Moderace Gigvanty upravila vaši nabídku", "en": "A Gigvanta moderator edited your job"},
  "subject.jobRemovedByModerator": {"cs": "Moderace Gigvanty odstranila vaši nabídku", "en": "A Gigvanta moderator removed your job"},
  "subject.postRemovedByModerator": {"cs": "Moderace Gigvanty odstranila váš příspěvek", "en": "A Gigvanta moderator removed your post"},
  "subject.commentRemovedByModerator": {"cs": "Moderace Gigvanty odstranila váš komentář", "en": "A Gigvanta moderator removed your comment"},
  "subject.listingApproved": {"cs": "Vaše nabídka byla schválena", "en": "Your job was approved"},
  "subject.listingDeclined": {"cs": "Vaše nabídka nebyla schválena", "en": "Your job wasn't approved"},
  "subject.supportReply": {"cs": "Podpora Gigvanty vám odpověděla", "en": "Gigvanta support replied"},
  "subject.supportReplyText": {"cs": "Odpověď podpory Gigvanty", "en": "Reply from Gigvanta support"},
  "subject.supportReplyAdmin": {"cs": "Podpora Gigvanty vám odpověděla", "en": "Gigvanta support replied"},
  "subject.many.applications": {"cs": "Novinky k vašim přihláškám", "en": "News about your applications"},
  "subject.many.messages": {"cs": "Máte nové zprávy na Gigvantě", "en": "You have new messages"},
  "subject.many.account": {"cs": "K vašemu účtu na Gigvantě", "en": "About your Gigvanta account"},
  "preheader": {"cs": "Něco na Gigvantě na vás čeká.", "en": "Something on Gigvanta is waiting for you."},
  "line.application": {"cs": "Nová přihláška na nabídku „{job}“.", "en": "New application for “{job}”."},
  "line.application.named": {"cs": "{name}: nová přihláška na nabídku „{job}“.", "en": "{name} applied for “{job}”."},
  "line.application.nojob": {"cs": "Nová přihláška na jednu z vašich nabídek.", "en": "A new application for one of your jobs."},
  "line.accepted": {"cs": "Vaše přihláška na „{job}“ byla přijata.", "en": "Your application for “{job}” was accepted."},
  "line.accepted.nojob": {"cs": "Jedna z vašich přihlášek byla přijata.", "en": "One of your applications was accepted."},
  "line.rejected": {"cs": "Vaše přihláška na „{job}“ nebyla přijata.", "en": "Your application for “{job}” wasn't accepted."},
  "line.rejected.nojob": {"cs": "Jedna z vašich přihlášek nebyla přijata.", "en": "One of your applications wasn't accepted."},
  "line.cancelled": {"cs": "Vaše místo v nabídce „{job}“ bylo zrušeno.", "en": "Your place on “{job}” was cancelled."},
  "line.cancelled.nojob": {"cs": "Jedno z vašich míst bylo zrušeno.", "en": "One of your places was cancelled."},
  "line.closed": {"cs": "Vaše přihláška na „{job}“ byla uzavřena.", "en": "Your application for “{job}” was closed."},
  "line.closed.nojob": {"cs": "Jedna z vašich přihlášek byla uzavřena.", "en": "One of your applications was closed."},
  "line.removed": {"cs": "Nabídku, na kterou jste se přihlásili, zaměstnavatel odstranil, a tak byla vaše přihláška uzavřena.", "en": "A job you applied for was removed by the employer, so your application was closed."},
  "line.removedByModerator": {"cs": "Nabídku, na kterou jste se přihlásili, odstranila moderace Gigvanty, a tak byla vaše přihláška uzavřena.", "en": "A job you applied for was removed by Gigvanta's moderators, so your application was closed."},
  "line.message.named": {"cs": "{name}: nová zpráva v chatu.", "en": "A new message from {name}."},
  "line.message": {"cs": "Nová zpráva v jednom z vašich chatů.", "en": "A new message in one of your chats."},
  "line.verification": {"cs": "Máme pro vás rozhodnutí o ověření.", "en": "There's news about your verification."},
  "line.restricted": {"cs": "Na vašem účtu je teď omezení.", "en": "There's a limit on your account now."},
  "line.jobHidden": {"cs": "Vaše nabídka „{job}“ je po nahlášení pozastavená, dokud ji neposoudí moderátor.", "en": "Your job “{job}” is on hold after reports until a moderator has reviewed it."},
  "line.jobHidden.nojob": {"cs": "Jedna z vašich nabídek je po nahlášení pozastavená, dokud ji neposoudí moderátor.", "en": "One of your jobs is on hold after reports until a moderator has reviewed it."},
  "line.jobEditedByModerator": {"cs": "Moderace Gigvanty upravila vaši nabídku „{job}“.", "en": "A Gigvanta moderator edited your job “{job}”."},
  "line.jobEditedByModerator.nojob": {"cs": "Moderace Gigvanty upravila jednu z vašich nabídek.", "en": "A Gigvanta moderator edited one of your jobs."},
  "line.jobRemovedByModerator": {"cs": "Moderace Gigvanty odstranila jednu z vašich nabídek.", "en": "A Gigvanta moderator removed one of your jobs."},
  "line.postRemovedByModerator": {"cs": "Moderace Gigvanty odstranila jeden z vašich příspěvků.", "en": "A Gigvanta moderator removed one of your posts."},
  "line.commentRemovedByModerator": {"cs": "Moderace Gigvanty odstranila jeden z vašich komentářů.", "en": "A Gigvanta moderator removed one of your comments."},
  "line.listingApproved": {"cs": "Moderace Gigvanty schválila vaši nabídku. Teď je zveřejněná na Gigvantě.", "en": "A Gigvanta moderator approved your job. It is now visible on Gigvanta."},
  "line.listingDeclined": {"cs": "Moderace Gigvanty vaši nabídku neschválila. Důvod a co upravit najdete u nabídky v sekci Moje nabídky.", "en": "A Gigvanta moderator didn't approve your job. The reason and what to change are with the job in My jobs."},
  "line.supportReply": {"cs": "Podpora Gigvanty odpověděla na váš dotaz. Odpověď najdete na Gigvantě v sekci Nápověda a podpora.", "en": "Gigvanta support replied to your question. The reply is on Gigvanta, under Help and support."},
  "line.supportReplyText": {"cs": "Podpora Gigvanty odpověděla na váš dotaz. Účet máte pozastavený, a tak vám odpověď posíláme celou sem: {reply}", "en": "Gigvanta support replied to your question. Your account is suspended, so here is the whole reply: {reply}"},
  "line.supportReplyAdmin": {"cs": "Podpora Gigvanty odpověděla na váš dotaz. Účet máte pozastavený, a tak vám správce Gigvanty napíše na tuto e-mailovou adresu.", "en": "Gigvanta support replied to your question. Your account is suspended, so a Gigvanta admin will write to you at this email address."},
  "more": {"cs": "a další ({n})", "en": "and {n} more"},
  "button": {"cs": "Otevřít na Gigvantě", "en": "Open on Gigvanta"},
  "orApp": {"cs": "nebo otevřete aplikaci Gigvanta", "en": "or open the Gigvanta app"},
  "safety": {"cs": "Držte se tématu práce a zůstaňte na Gigvantě: nesdílejte svou adresu, fotky ani jiné aplikace, nikdy nic neplaťte, scházejte se jen na veřejných místech a řekněte o tom rodiči nebo jinému dospělému, kterému věříte. Pokud vám něco nesedí, použijte v chatu Nahlásit nebo Zablokovat.", "en": "Keep it about the job and on Gigvanta: don't share your address, photos or other apps, never pay anything, meet only in public, and tell a parent or another adult you trust. If anything feels wrong, use Report or Block in the chat."},
  "footer.why": {"cs": "Tento e-mail dostáváte, protože máte účet na Gigvantě.", "en": "You get this email because you have a Gigvanta account."},
  "footer.stop": {"cs": "Zrušit tyto e-maily", "en": "Stop these emails"},
  "footer.choose": {"cs": "Vybrat, které e-maily dostáváte", "en": "Choose which emails you get"},
  "footer.privacy": {"cs": "Soukromí", "en": "Privacy"},
  "footer.noreply": {"cs": "Je to automatická zpráva, neodpovídejte na ni prosím.", "en": "This is an automatic message, so please don't reply to it."},
  "subject.alerts": {"cs": "Nové nabídky k vašim uloženým hledáním", "en": "New jobs for your saved searches"},
  "label.applications": {"cs": "Přihlášky", "en": "Applications"},
  "label.messages": {"cs": "Zprávy", "en": "Messages"},
  "label.account": {"cs": "Účet", "en": "Account"},
  "label.alerts": {"cs": "Uložená hledání", "en": "Saved searches"},
  "tag.application": {"cs": "Přihláška", "en": "Application"},
  "tag.accepted": {"cs": "Přijato", "en": "Accepted"},
  "tag.rejected": {"cs": "Nepřijato", "en": "Not accepted"},
  "tag.cancelled": {"cs": "Zrušeno", "en": "Cancelled"},
  "tag.closed": {"cs": "Uzavřeno", "en": "Closed"},
  "tag.message": {"cs": "Zpráva", "en": "Message"},
  "tag.verification": {"cs": "Ověření", "en": "Verification"},
  "tag.restricted": {"cs": "Omezení", "en": "Restriction"},
  "tag.jobHidden": {"cs": "Pozastaveno", "en": "On hold"},
  "tag.moderation": {"cs": "Moderace", "en": "Moderation"},
  "tag.listing": {"cs": "Nabídka", "en": "Listing"},
  "tag.support": {"cs": "Podpora", "en": "Support"},
  "alerts.intro": {"cs": "Na Gigvantě přibyly nabídky, které odpovídají vašim uloženým hledáním.", "en": "There are new jobs on Gigvanta that match your saved searches."},
  "alerts.more": {"cs": "a další ({n})", "en": "and {n} more"},
  "alerts.count": {"cs": "Nové nabídky: {n}", "en": "New jobs: {n}"},
  "alerts.someSearch": {"cs": "Jedno z vašich uložených hledání", "en": "One of your saved searches"},
  "alerts.aJob": {"cs": "Jedna z nabídek", "en": "A job"},
  "alerts.why": {"cs": "Tento e-mail dostáváte, protože jste u uloženého hledání zapnuli e-maily.", "en": "You get this email because you turned on emails for a saved search."}
}$texts$::jsonb;
$fn$;

revoke all on function private.email_texts() from public, anon, authenticated;

-- As in 20261229000100_listing_review.sql; a support item takes
-- line.supportReply (grey) and tag.support; a reply to a suspended account
-- line.supportReplyText, with the reply in place of {reply} (escaped, as
-- written), or line.supportReplyAdmin, without it.
create or replace function private.email_compose(p_to text, p_grp text, p_role text, p_items jsonb,
                                                  p_minor boolean, p_user uuid)
returns jsonb
language plpgsql stable
set search_path = ''
as $$
declare
  c_site    constant text := 'https://gigvanta.eu/';
  c_font    constant text := $f$Inter,-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif$f$;
  c_heading constant text := $f$'Space Grotesk',Inter,-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif$f$;
  v_t       jsonb := private.email_texts();
  v_w       jsonb := private.email_wrapper();
  v_count   int := coalesce(jsonb_array_length(p_items), 0);
  v_first   jsonb := p_items -> 0;
  v_subject text;
  v_link    text;
  v_stop    text;
  v_choose  text := c_site || '#/settings/emails';
  v_privacy text := c_site || '#/privacy';
  v_lines   jsonb := '[]';
  v_item    jsonb;
  v_base    text;
  v_key     text;
  v_tag     text;
  v_lang    text;
  v_line    text;
  v_html    text := '';
  v_text    text[] := '{}';
  v_foot    text := '';
  v_p       text;
  v_box     text;
  v_muted   text;
  v_foot_p  text;
  v_a       text;
  v_strong  text := '<strong>';
  v_items   text;
  v_gap     text := '<tr><td height="10" style="height:10px;font-size:1px;line-height:1px;">&nbsp;</td></tr>' || chr(10);
  v_tags    jsonb;
  i         int;
begin
  if v_count = 0 or p_grp is null or p_grp not in ('applications', 'messages', 'account') then
    raise exception 'email_compose: no items, or an unknown group';
  end if;

  -- How each status tag looks: lime fill, grey fill, or an outline.
  v_tags := jsonb_build_object(
    'lime', '<span style="display:inline-block;background-color:#C5F653;color:#111310;',
    'grey', '<span class="gv-tag2" style="display:inline-block;background-color:#E2E2D9;color:#111310;',
    'line', '<span class="gv-tag3" style="display:inline-block;border:1px solid #767D70;color:#111310;');

  -- The item lines, chosen per item: without the job when it was left out,
  -- with the name when there is one and the line has a named twin. Each line
  -- is kept as text (for the plain part) and as HTML, with the job and the
  -- name escaped and bold.
  for v_item in select e.value from jsonb_array_elements(p_items) with ordinality e order by e.ordinality limit 10 loop
    v_base := 'line.' || case v_item ->> 'kind'
      when 'application' then 'application'
      when 'application_status' then case v_item ->> 'title'
        when 'Application accepted' then 'accepted' when 'Application rejected' then 'rejected'
        when 'Place cancelled' then 'cancelled' when 'Application closed' then 'closed' end
      when 'job_removed' then case v_item ->> 'title'
        when 'Job removed by a moderator' then 'removedByModerator' else 'removed' end
      when 'message' then 'message'
      when 'verification' then 'verification'
      when 'account_restricted' then 'restricted'
      when 'job_hidden' then 'jobHidden'
      when 'moderation' then case v_item ->> 'title'
        when 'Job edited by a moderator' then 'jobEditedByModerator'
        when 'Job removed by a moderator' then 'jobRemovedByModerator'
        when 'Post removed by a moderator' then 'postRemovedByModerator'
        when 'Comment removed by a moderator' then 'commentRemovedByModerator' end
      when 'listing_review' then case v_item ->> 'title'
        when 'Listing approved' then 'listingApproved'
        when 'Listing not approved' then 'listingDeclined' end
      when 'support' then case v_item ->> 'title'
        when 'Reply from Gigvanta support' then 'supportReply'
        -- A suspended adult's email carries the reply (private.email_items_for
        -- gives it only to an adult); else no text.
        when 'Reply from Gigvanta support by email'
          then case when v_item ->> 'reply' is not null then 'supportReplyText' else 'supportReplyAdmin' end
        when 'Reply from Gigvanta support, an admin writes' then 'supportReplyAdmin' end
    end;
    v_key := case
      when v_item ->> 'job' is null and v_t ? (v_base || '.nojob') then v_base || '.nojob'
      when v_item ->> 'name' is not null and v_t ? (v_base || '.named') then v_base || '.named'
      else v_base
    end;
    if v_key is null or not v_t ? v_key then
      raise exception 'email_compose: no line for %/%', v_item ->> 'kind', v_item ->> 'title';
    end if;
    v_tag := 'tag.' || case when substring(v_base from 6) in ('removed', 'removedByModerator') then 'closed'
                            when v_item ->> 'kind' = 'moderation' then 'moderation'
                            when v_item ->> 'kind' = 'listing_review' then 'listing'
                            when v_item ->> 'kind' = 'support' then 'support'
                            else substring(v_base from 6) end;
    -- Placeholders become control characters first, so a name, a title or a
    -- reply holding "{job}", "{name}" or "{reply}" is never filled in again.
    -- The reply goes in last.
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'cs', replace(replace(replace(replace(replace(replace(v_t -> v_key ->> 'cs', '{job}', chr(1)), '{name}', chr(2)),
                                            '{reply}', chr(3)),
                                    chr(2), coalesce(v_item ->> 'name', '')), chr(1), coalesce(v_item ->> 'job', '')),
                    chr(3), coalesce(v_item ->> 'reply', '')),
      'en', replace(replace(replace(replace(replace(replace(v_t -> v_key ->> 'en', '{job}', chr(1)), '{name}', chr(2)),
                                            '{reply}', chr(3)),
                                    chr(2), coalesce(v_item ->> 'name', '')), chr(1), coalesce(v_item ->> 'job', '')),
                    chr(3), coalesce(v_item ->> 'reply', '')),
      'cs_html', replace(replace(replace(private.email_html(replace(replace(replace(v_t -> v_key ->> 'cs', '{job}', chr(1)),
                                                                               '{name}', chr(2)), '{reply}', chr(3))),
                                         chr(2), v_strong || private.email_html(coalesce(v_item ->> 'name', '')) || '</strong>'),
                                 chr(1), v_strong || private.email_html(coalesce(v_item ->> 'job', '')) || '</strong>'),
                         chr(3), private.email_html(coalesce(v_item ->> 'reply', ''))),
      'en_html', replace(replace(replace(private.email_html(replace(replace(replace(v_t -> v_key ->> 'en', '{job}', chr(1)),
                                                                               '{name}', chr(2)), '{reply}', chr(3))),
                                         chr(2), v_strong || private.email_html(coalesce(v_item ->> 'name', '')) || '</strong>'),
                                 chr(1), v_strong || private.email_html(coalesce(v_item ->> 'job', '')) || '</strong>'),
                         chr(3), private.email_html(coalesce(v_item ->> 'reply', ''))),
      'tag', v_tag,
      'look', case when v_tag in ('tag.application', 'tag.accepted', 'tag.message')
                        or v_base = 'line.listingApproved' then 'lime'
                   when v_tag in ('tag.closed', 'tag.verification') or v_base = 'line.jobEditedByModerator' then 'line'
                   else 'grey' end));
    if not v_t ? v_tag then
      raise exception 'email_compose: no tag %', v_tag;
    end if;
  end loop;

  if v_count = 1 then
    v_key := 'subject.' || substring(v_key from '^line\.([A-Za-z]+)');
    if v_key in ('subject.removed', 'subject.removedByModerator') then v_key := 'subject.closed'; end if;
    v_link := c_site || private.email_link(v_first ->> 'kind', v_first ->> 'title', (v_first ->> 'link_id')::uuid);
  else
    v_key := 'subject.many.' || p_grp;
    v_link := c_site || private.email_group_link(p_grp, p_role);
  end if;
  if not v_t ? v_key then
    raise exception 'email_compose: no subject %', v_key;
  end if;
  v_subject := (v_t -> v_key ->> 'cs') || ' / ' || (v_t -> v_key ->> 'en');
  v_stop := c_site || '#/email-off?t='
            || private.email_stop_token(coalesce(p_user, '00000000-0000-0000-0000-000000000000'::uuid))
            || '&g=' || p_grp;

  -- The look of supabase/templates/confirmation.html.
  -- The items are rows of one table, which carries the font, with a
  -- 10 px row between two of them.
  v_items := '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="font-family:'
             || c_font || ';">' || chr(10);
  v_box := '<tr><td class="gv-box" bgcolor="#F5F5EF" style="background-color:#F5F5EF;border-left:5px solid #C5F653;'
           || 'border-radius:0 6px 6px 0;padding:13px 16px 14px 14px;">';
  v_p := '<p class="gv-text" style="margin:8px 0 0 0;font-size:15px;line-height:1.5;color:#111310;">';
  v_muted := '<p class="gv-muted" style="margin:0 0 16px 0;font-family:' || c_font
             || ';font-size:14px;line-height:1.55;color:#50564C;">';
  v_foot_p := '<p style="margin:0 0 10px 0;font-family:' || c_font
              || ';font-size:12px;line-height:1.6;color:#ABB1A4;"';
  v_a := '" target="_blank" style="color:#F2F3EC;text-decoration:underline;">';

  foreach v_lang in array array['cs', 'en'] loop
    if v_lang = 'cs' then
      v_html := v_html || '<tr><td class="gv-pad" style="padding:36px 36px 12px 36px;">' || chr(10);
    else
      v_html := v_html
        || '<tr><td class="gv-pad" style="padding:8px 36px 0 36px;"><table role="presentation" width="100%" '
        || 'cellpadding="0" cellspacing="0" border="0">' || chr(10)
        || '<tr><td class="gv-rule" style="border-top:1px solid #E2E2D9;font-size:1px;line-height:1px;height:1px;">'
        || '&nbsp;</td></tr></table>' || chr(10) || '</td></tr>' || chr(10)
        || '<tr><td class="gv-pad" lang="en" style="padding:28px 36px 20px 36px;">' || chr(10);
      v_text := v_text || array['', '---', ''];
    end if;
    v_html := v_html
      || '<table role="presentation" cellpadding="0" cellspacing="0" border="0" style="margin:0 0 14px 0;"><tr>'
      || '<td class="gv-lang" bgcolor="#111310" style="background-color:#111310;border-radius:3px;padding:3px 7px;'
      || 'font-family:' || c_font || ';font-size:11px;line-height:14px;font-weight:700;letter-spacing:1.2px;color:#C5F653;">'
      || upper(v_lang) || '</td></tr></table>' || chr(10)
      || case when v_lang = 'cs' then '<h1 class="gv-text gv-h1" style="margin:0 0 16px 0;font-family:' || c_heading
                                      || ';font-size:30px;line-height:1.1;'
              else '<h2 class="gv-text" style="margin:0 0 16px 0;font-family:' || c_heading || ';font-size:24px;line-height:1.1;'
         end
      || 'font-weight:700;letter-spacing:-0.8px;color:#111310;">' || private.email_html(v_t -> v_key ->> v_lang)
      || case when v_lang = 'cs' then '</h1>' else '</h2>' end || chr(10);
    v_text := v_text || array[v_t -> v_key ->> v_lang, ''];

    v_html := v_html || v_items;
    for i in 0 .. jsonb_array_length(v_lines) - 1 loop
      v_html := v_html || case when i > 0 then v_gap else '' end || v_box || (v_tags ->> (v_lines -> i ->> 'look'))
        || 'border-radius:3px;padding:2px 7px;font-size:11px;line-height:15px;font-weight:700;'
        || 'letter-spacing:0.9px;text-transform:uppercase;">'
        || private.email_html(v_t -> (v_lines -> i ->> 'tag') ->> v_lang) || '</span>'
        || v_p || (v_lines -> i ->> (v_lang || '_html')) || '</p></td></tr>' || chr(10);
      v_text := v_text || (case when v_count > 1 then '- ' else '' end || (v_lines -> i ->> v_lang));
    end loop;
    v_html := v_html || '</table>' || chr(10);
    if v_count > 10 then
      v_line := replace(v_t -> 'more' ->> v_lang, '{n}', (v_count - 10)::text);
      v_html := v_html || '<p class="gv-muted" style="margin:10px 0 0 0;font-family:' || c_font
                || ';font-size:14px;line-height:1.55;color:#50564C;">' || private.email_html(v_line) || '</p>' || chr(10);
      v_text := v_text || v_line;
    end if;

    v_html := v_html
      || '<table role="presentation" class="gv-full" cellpadding="0" cellspacing="0" border="0" style="margin:16px 0 14px 0;">' || chr(10)
      || case when v_lang = 'cs'
           then '<tr><td class="gv-btn gv-full" bgcolor="#C5F653" style="mso-padding-alt:15px 28px;background-color:#C5F653;'
                || 'border-radius:10px;border-bottom:3px solid #9CC52F;"><a href="' || private.email_html(v_link)
                || '" target="_blank" style="display:inline-block;padding:15px 28px;font-family:' || c_font
                || ';font-size:17px;'
           else '<tr><td class="gv-btn2 gv-full" style="mso-padding-alt:14px 27px;border:2px solid #111310;border-radius:10px;">'
                || '<a href="' || private.email_html(v_link) || '" target="_blank" style="display:inline-block;padding:14px 27px;'
                || 'font-family:' || c_font || ';font-size:16px;'
         end
      || 'font-weight:700;line-height:20px;color:#111310;text-decoration:none;border-radius:10px;">'
      || private.email_html(v_t -> 'button' ->> v_lang) || '&nbsp;&rarr;</a></td></tr></table>' || chr(10)
      || v_muted || private.email_html(v_t -> 'orApp' ->> v_lang) || '</p>' || chr(10);
    v_text := v_text || array['', (v_t -> 'button' ->> v_lang) || ': ' || v_link, v_t -> 'orApp' ->> v_lang];

    if p_minor and p_grp = 'messages' then
      v_html := v_html
        || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="margin:4px 0 8px 0;">'
        || '<tr><td class="gv-box gv-boxline" bgcolor="#F5F5EF" style="background-color:#F5F5EF;border:1px solid #E2E2D9;'
        || 'border-radius:6px;padding:12px 14px;"><p class="gv-text" style="margin:0;font-family:' || c_font
        || ';font-size:14px;line-height:1.55;color:#111310;">'
        || private.email_html(v_t -> 'safety' ->> v_lang) || '</p></td></tr></table>' || chr(10);
      v_text := v_text || array['', v_t -> 'safety' ->> v_lang];
    end if;
    v_html := v_html || '</td></tr>' || chr(10);

    v_foot := v_foot || v_foot_p || case when v_lang = 'en' then ' lang="en"' else '' end || '>'
      || private.email_html(v_t -> 'footer.why' ->> v_lang) || ' '
      || '<a href="' || private.email_html(v_stop) || v_a || private.email_html(v_t -> 'footer.stop' ->> v_lang)
      || '</a> &middot; <a href="' || private.email_html(v_choose) || v_a
      || private.email_html(v_t -> 'footer.choose' ->> v_lang)
      || '</a> &middot; <a href="' || private.email_html(v_privacy) || v_a
      || private.email_html(v_t -> 'footer.privacy' ->> v_lang) || '</a>. '
      || private.email_html(v_t -> 'footer.noreply' ->> v_lang) || '</p>' || chr(10);
  end loop;

  v_text := v_text || array['', '---', ''];
  foreach v_lang in array array['cs', 'en'] loop
    v_text := v_text || array[
      v_t -> 'footer.why' ->> v_lang,
      (v_t -> 'footer.stop' ->> v_lang) || ': ' || v_stop,
      (v_t -> 'footer.choose' ->> v_lang) || ': ' || v_choose,
      (v_t -> 'footer.privacy' ->> v_lang) || ': ' || v_privacy,
      v_t -> 'footer.noreply' ->> v_lang,
      ''];
  end loop;

  return jsonb_build_object(
    'from', (select c.from_address from private.email_config c where c.id),
    'to', jsonb_build_array(p_to),
    'subject', v_subject,
    'html', replace(replace(replace(v_w ->> 'head', '{{title}}', 'Gigvanta'), '{{preheader}}',
                            private.email_html((v_t -> 'preheader' ->> 'cs') || ' / ' || (v_t -> 'preheader' ->> 'en'))),
                    '{{label}}', private.email_html(v_t -> ('label.' || p_grp) ->> 'cs') || ' &middot; '
                                 || private.email_html(v_t -> ('label.' || p_grp) ->> 'en'))
            || v_html || (v_w ->> 'foot_open') || v_foot || (v_w ->> 'foot_close'),
    'text', array_to_string(v_text, chr(10)),
    'headers', jsonb_build_object('List-Unsubscribe', '<' || v_stop || '>'));
end;
$$;

revoke all on function private.email_compose(text, text, text, jsonb, boolean, uuid) from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 7. Grants
-- -----------------------------------------------------------------------------

revoke all on function private.support_turnstile_secret() from public, anon, authenticated;
revoke all on function private.support_client_ip() from public, anon, authenticated;
revoke all on function private.support_bot_run(timestamptz) from public, anon, authenticated;
revoke all on function private.mod_conflict(uuid, uuid) from public, anon, authenticated;
revoke all on function private.log_row_person(text, uuid) from public, anon, authenticated;
revoke all on function private.support_visible(uuid, text, uuid, text, text, text) from public, anon, authenticated;
revoke all on function private.support_name_stem(text) from public, anon, authenticated;
revoke all on function private.support_names_staff(uuid, text) from public, anon, authenticated;
revoke all on function public.submit_support_request(text, text, text, text, text, text) from public, anon, authenticated;
revoke all on function public.my_support_requests() from public, anon, authenticated;
revoke all on function public.mod_support_queue(text) from public, anon, authenticated;
revoke all on function public.mod_support_reply(uuid, text) from public, anon, authenticated;
revoke all on function public.mod_support_done(uuid, boolean) from public, anon, authenticated;
revoke all on function public.mod_log(int) from public, anon, authenticated;
revoke all on function public.export_my_data() from public, anon, authenticated;

grant execute on function public.submit_support_request(text, text, text, text, text, text) to anon, authenticated;
grant execute on function public.my_support_requests() to authenticated;
grant execute on function public.mod_support_queue(text) to authenticated;
grant execute on function public.mod_support_reply(uuid, text) to authenticated;
grant execute on function public.mod_support_done(uuid, boolean) to authenticated;
grant execute on function public.mod_log(int) to authenticated;
grant execute on function public.export_my_data() to authenticated;

-- -----------------------------------------------------------------------------
-- 8. The minute job
-- -----------------------------------------------------------------------------

-- Where pg_cron is available (as in 20261216000100_email_sending.sql); it may
-- not stop this migration. Running it again changes nothing: cron.schedule
-- replaces a job of the same name.
do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron') then
    create extension if not exists pg_cron with schema pg_catalog;
    perform cron.schedule('gigvanta-support', '* * * * *', 'select private.support_bot_run()');
  else
    raise notice 'support bot check not scheduled: pg_cron is not available';
  end if;
exception when others then
  raise notice 'support bot check not scheduled: %', sqlerrm;
end $$;

notify pgrst, 'reload schema';
