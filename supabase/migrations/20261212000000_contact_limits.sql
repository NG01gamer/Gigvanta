-- Gigvanta: asking whether someone is under 18 is rate limited.
--
--   1. public.contact_check(other) answered "minor_contact" for anyone under
--      18 and null for an adult, as often as asked, so any account could
--      sort every profile into under and over 18 (birth years are private).
--      Every call now counts under its own kind, 'contact_check', and the
--      function is volatile so that the count is kept.
--   2. A refused new chat said the same, and wasn't counted either: the
--      refusal raised, which rolled back the count with the insert, and the
--      limit was only checked after it. Now both limits are checked first,
--      for every new chat, and a refused one is answered without an error
--      (HTTP 403, the reason in the X-Gigvanta-Refusal header, nothing
--      inserted), so its count under 'contact_check' stays.
--   3. contact_check said "go ahead" whenever a chat already existed, even
--      when reports had restricted the account and its messages to the
--      young person would be refused. It now answers what sending would.
--   4. private.may_be_minor (account deletion) read the birth year as it is
--      now, so an adult who lowered theirs before deleting the account
--      counted as maybe a minor and their chats with minors weren't kept.
--      It now counts the oldest birth year given, as
--      private.is_minor_sender does.

-- -----------------------------------------------------------------------------
-- 1. The limits
-- -----------------------------------------------------------------------------

insert into private.rate_limits (kind, per, new_account, established) values
  ('contact_check', interval '1 hour', 10,  30),
  ('contact_check', interval '1 day',  20, 100)
on conflict (kind, per) do nothing;

-- Whether one more `p_kind` would go over one of its limits for the
-- signed-in caller.
create or replace function private.rate_limit_reached(p_kind text)
returns boolean
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
declare
  v_me  uuid := auth.uid();
  v_new boolean;
  v_lim record;
  v_n   int;
begin
  if v_me is null then return false; end if;
  select coalesce(p.created_at > now() - interval '1 day', true) into v_new from public.profiles p where p.id = v_me;
  v_new := coalesce(v_new, true);
  for v_lim in select * from private.rate_limits where kind = p_kind loop
    select count(*) into v_n from private.rate_events e
     where e.user_id = v_me and e.kind = p_kind and e.at > clock_timestamp() - v_lim.per;
    if v_n >= (case when v_new then v_lim.new_account else v_lim.established end) then
      return true;
    end if;
  end loop;
  return false;
end;
$$;

-- Refuses (HTTP 429) when one more `p_kind` would go over a limit, without
-- counting it.
create or replace function private.rate_limit_check(p_kind text)
returns void
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
begin
  if private.rate_limit_reached(p_kind) then
    raise exception using errcode = 'PT429', hint = 'rate_limit', detail = p_kind,
      message = 'You''re sending a lot in a short time. Wait a little and it will go through.';
  end if;
end;
$$;

-- Counts one `p_kind` for the signed-in caller, or refuses it (HTTP 429).
-- Unchanged, but for sharing the check above.
create or replace function private.rate_limit(p_kind text)
returns void
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
declare
  v_me uuid := auth.uid();
begin
  if v_me is null then return; end if;
  -- Held until the request's transaction ends, so the next one counts this.
  perform pg_advisory_xact_lock(hashtextextended(v_me::text || ':rate:' || p_kind, 0));
  perform private.rate_limit_check(p_kind);
  insert into private.rate_events (user_id, kind) values (v_me, p_kind);
  delete from private.rate_events where user_id = v_me and at < clock_timestamp() - interval '1 day';
end;
$$;

-- -----------------------------------------------------------------------------
-- 2. New chats: limits first, and a refusal that stays counted
-- -----------------------------------------------------------------------------

-- Answers the request with HTTP 403 and the reason in a header, without an
-- error, so that what the request counted is kept. The caller then skips
-- the row (returns null from its before-insert trigger).
create or replace function private.refuse_contact_quietly(p_why text)
returns void
language plpgsql volatile
set search_path = public, pg_temp
as $$
begin
  perform set_config('response.status', '403', true);
  perform set_config('response.headers', jsonb_build_array(jsonb_build_object('X-Gigvanta-Refusal', p_why))::text, true);
end;
$$;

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
  -- Both limits before the answer, so that over either one every new chat
  -- gets the same 429, whoever it is with.
  perform private.rate_limit_check('contact_check');
  perform private.rate_limit_check('conversation');
  v_other := case when v_me = new.user_a then new.user_b else new.user_a end;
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

-- -----------------------------------------------------------------------------
-- 1 + 3. contact_check
-- -----------------------------------------------------------------------------

-- Asked by the app before it opens a chat with someone: {"refusal": why the
-- server would refuse it, or null}. Each call counts (HTTP 429 over the
-- limit), as a refused new chat does.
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
  perform private.rate_limit('contact_check');
  -- A chat that already exists: what sending a message in it would answer.
  if exists (select 1 from public.conversations c
              where c.user_a = least(v_me, p_other) and c.user_b = greatest(v_me, p_other) and c.job_id is null) then
    return jsonb_build_object('refusal', private.contact_refusal(v_me, p_other, false));
  end if;
  return jsonb_build_object('refusal', private.contact_refusal(v_me, p_other, true));
end;
$$;

-- -----------------------------------------------------------------------------
-- 4. private.may_be_minor: the oldest birth year given
-- -----------------------------------------------------------------------------

create or replace function private.may_be_minor(p_user uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select coalesce((select private.prague_year() - f.birth_year - 1 < 18
                     from private.birth_year_floor f where f.user_id = p_user), false);
$$;

revoke all on function private.rate_limit_reached(text) from public, anon, authenticated;
revoke all on function private.rate_limit_check(text) from public, anon, authenticated;
revoke all on function private.rate_limit(text) from public, anon, authenticated;
revoke all on function private.refuse_contact_quietly(text) from public, anon, authenticated;
revoke all on function private.conversations_safety() from public, anon, authenticated;
revoke all on function private.may_be_minor(uuid) from public, anon, authenticated;
revoke all on function public.contact_check(uuid) from public, anon;
grant execute on function public.contact_check(uuid) to authenticated, service_role;
