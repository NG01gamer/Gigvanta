-- Moderators: people Gigvanta names (the owner adds them in the SQL editor,
-- see supabase/README.md) decide reports from a signed-in account, through
-- functions that check they are moderators. Every decision goes in a log.
--
-- Additive only: two new tables nobody but the server and the operator can
-- read or write, a helper in `private`, and new functions. The 1.0 and 1.1
-- desktop apps use none of them. The operator's own tools
-- (moderation_queue, moderation_resolve, moderation_reset_rate_limits) stay
-- as they are, for the service key only.

-- -----------------------------------------------------------------------------
-- 1. Who moderates, and what they decided
-- -----------------------------------------------------------------------------

create table if not exists public.moderators (
  user_id    uuid primary key references public.profiles(id) on delete cascade,
  note       text check (char_length(note) <= 200),
  created_at timestamptz not null default now()
);

-- No foreign key on moderator_id: the log outlives the moderator's account.
-- `view` rows record that a moderator opened someone's ID documents
-- (decision 'opened').
create table if not exists public.moderation_log (
  id           bigint generated always as identity primary key,
  moderator_id uuid not null,
  action       text not null check (action in ('verification', 'report', 'view')),
  target_kind  text not null,
  target_id    uuid not null,
  decision     text not null,
  note         text check (char_length(note) <= 2000),
  created_at   timestamptz not null default now()
);

create index if not exists moderation_log_target_idx on public.moderation_log (target_kind, target_id);

-- Row-level security on with no policies: only service_role (which bypasses
-- it) and the security-definer functions below reach these rows.
alter table public.moderators enable row level security;
alter table public.moderation_log enable row level security;

-- -----------------------------------------------------------------------------
-- 2. The check
-- -----------------------------------------------------------------------------

create or replace function private.is_moderator(p uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select p is not null and exists (select 1 from public.moderators m where m.user_id = p);
$$;

-- -----------------------------------------------------------------------------
-- 3. What a moderator can call
-- -----------------------------------------------------------------------------

-- Whether the caller is a moderator (the website shows the Moderation page).
create or replace function public.am_i_moderator()
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select private.is_moderator(auth.uid());
$$;

-- The open reports, one row per reported item as in public.moderation_queue
-- (kept copies of deleted accounts' content included), most recently reported
-- first, each with `own_case`: the item is the caller's own (their job, post,
-- comment, message or account), which they can't decide.
create or replace function public.mod_report_queue()
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_me uuid := auth.uid();
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  return coalesce((
    select jsonb_agg(to_jsonb(q) || jsonb_build_object('own_case', coalesce(q.account_id = v_me, false))
                     order by q.last_reported desc, q.target_kind, q.target_id)
      from (select * from public.moderation_queue mq
             order by mq.last_reported desc, mq.target_kind, mq.target_id
             limit 500) q), '[]'::jsonb);
end;
$$;

-- A moderator's decision on the reports about one item: the same effect as
-- the operator's public.moderation_resolve (which it calls), then a log row.
-- Nobody decides about their own content or account.
create or replace function public.mod_resolve_report(p_target_kind text, p_target_id uuid, p_decision text,
                                                     p_note text default null)
returns void
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me   uuid := auth.uid();
  v_note text := nullif(btrim(p_note), '');
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  if p_decision is null or p_decision not in ('restore', 'uphold') then
    raise exception 'decision must be restore or uphold' using errcode = '22023';
  end if;
  if p_target_kind is null or p_target_kind not in ('job', 'post', 'comment', 'user', 'message') then
    raise exception 'unknown target kind %', p_target_kind using errcode = '22023';
  end if;
  if p_target_id is null then
    raise exception 'target is missing' using errcode = '22023';
  end if;
  if v_note is not null and char_length(v_note) > 2000 then
    raise exception 'the note is too long' using errcode = '22001';
  end if;
  if private.report_target_owner(p_target_kind, p_target_id) = v_me
     or private.reported_account(p_target_kind, p_target_id) = v_me then
    raise exception 'moderators can''t decide reports about their own content or account'
      using errcode = '42501', hint = 'own_case';
  end if;

  perform public.moderation_resolve(p_target_kind, p_target_id, p_decision, v_note);

  insert into public.moderation_log (moderator_id, action, target_kind, target_id, decision, note)
  values (v_me, 'report', p_target_kind, p_target_id, p_decision, v_note);
end;
$$;

-- The newest decisions (all moderators'), newest first: p_limit of them,
-- 1 to 200. Each row also has the moderator's current name, while the account
-- exists.
create or replace function public.mod_log(p_limit int default 50)
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
begin
  if not private.is_moderator(auth.uid()) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  return coalesce((
    select jsonb_agg(to_jsonb(l) || jsonb_build_object('moderator_name', p.display_name) order by l.id desc)
      from (select * from public.moderation_log ml
             order by ml.id desc
             limit greatest(1, least(coalesce(p_limit, 50), 200))) l
      left join public.profiles p on p.id = l.moderator_id), '[]'::jsonb);
end;
$$;

-- -----------------------------------------------------------------------------
-- 4. Grants, written out (default privileges only cover the role that set them)
-- -----------------------------------------------------------------------------

revoke all on function private.is_moderator(uuid) from public, anon, authenticated;
-- Storage policies (a signed-in moderator reading ID documents) call it.
grant execute on function private.is_moderator(uuid) to authenticated, service_role;

revoke all on function public.am_i_moderator(), public.mod_report_queue(),
  public.mod_resolve_report(text, uuid, text, text), public.mod_log(int) from public, anon, authenticated;
grant execute on function public.am_i_moderator(), public.mod_report_queue(),
  public.mod_resolve_report(text, uuid, text, text), public.mod_log(int) to authenticated;

revoke all on public.moderators, public.moderation_log from public, anon, authenticated;
grant all on public.moderators, public.moderation_log to service_role;
revoke all on sequence public.moderation_log_id_seq from public, anon, authenticated;
grant usage, select on sequence public.moderation_log_id_seq to service_role;
