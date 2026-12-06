-- Gigvanta: age rules count the year in Prague, as the app does.
--
-- Ages are counted from the birth year alone (this year - birth year - 1),
-- and "this year" was extract(year from now()): the year in the database's
-- time zone, which is UTC. The app counted the computer's own year. From
-- midnight to 1:00 on 1 January in Prague (UTC is still on 31 December) the
-- app let a 15-year-old sign up and the server refused them with a bare
-- "Database error", and a worker who had just turned 15 by the year saw jobs
-- for 15-year-olds that the server hid and wouldn't let them apply to.
-- Gigvanta is for Prague, so both now count Prague's calendar year; the app
-- does the same (SafetyService::yearInPrague).
--
-- Earlier migrations are deployed and left untouched; this adds
-- private.prague_year and replaces the four functions that counted the year
-- (their bodies are otherwise unchanged; create or replace keeps their
-- owners and grants).

create or replace function private.prague_year(p_at timestamptz default now())
returns int
language sql stable
set search_path = public, pg_temp
as $$
  select extract(year from p_at at time zone 'Europe/Prague')::int;
$$;

revoke all on function private.prague_year(timestamptz) from public, anon, authenticated;
-- private.private_details_guard runs as the signed-in user and calls it.
grant execute on function private.prague_year(timestamptz) to authenticated, service_role;

-- Conservative age of the current viewer: workers with a birth year get
-- (Prague's year - birth_year - 1); everyone else 999 (no age limit).
create or replace function public.viewer_max_age()
returns int
language sql stable security definer
set search_path = public, pg_temp
as $$
  select coalesce(
    (select private.prague_year() - d.birth_year - 1
       from public.profiles p
       join public.private_details d on d.user_id = p.id
      where p.id = auth.uid() and p.role = 'worker' and d.birth_year is not null),
    999);
$$;

-- A worker's conservative age, as public.viewer_max_age() counts the
-- caller's; 999 when there is no limit to apply.
create or replace function private.worker_max_age(p_user uuid)
returns int
language sql stable security definer
set search_path = public, pg_temp
as $$
  select coalesce(
    (select private.prague_year() - d.birth_year - 1
       from public.profiles p
       join public.private_details d on d.user_id = p.id
      where p.id = p_user and p.role = 'worker' and d.birth_year is not null),
    999);
$$;

-- Workers must give a birth year with conservative age (Prague's year -
-- birth_year - 1) >= 15. Raising here makes GoTrue reject the sign-up.
create or replace function private.handle_new_user()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  meta    jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
  v_name  text  := btrim(coalesce(meta ->> 'full_name', ''));
  v_role  text  := lower(btrim(coalesce(meta ->> 'role', '')));
  v_by_tx text  := btrim(coalesce(meta ->> 'birth_year', ''));
  v_by    int;
  v_year  int   := private.prague_year();
  colors  text[] := array['#4F7CAC', '#E07A5F', '#3D9970', '#9B5DE5', '#F2A541', '#2A9D8F', '#D1495B', '#5C6BC0'];
begin
  if v_name = '' or char_length(v_name) > 100 then
    raise exception 'MW_SIGNUP: full_name is required (1..100 characters)' using errcode = '22023';
  end if;
  if v_role not in ('worker', 'employer') then
    raise exception 'MW_SIGNUP: role must be worker or employer' using errcode = '22023';
  end if;
  if v_by_tx <> '' then
    if v_by_tx !~ '^[0-9]{4}$' then
      raise exception 'MW_SIGNUP: birth_year must be a 4-digit year' using errcode = '22023';
    end if;
    v_by := v_by_tx::int;
    if v_by < 1900 or v_by > v_year then
      raise exception 'MW_SIGNUP: birth_year out of range' using errcode = '22023';
    end if;
  end if;
  if v_role = 'worker' then
    if v_by is null then
      raise exception 'MW_SIGNUP: workers must provide birth_year' using errcode = '22023';
    end if;
    if v_year - v_by - 1 < 15 then
      raise exception 'MW_SIGNUP: workers must be at least 15 years old' using errcode = '22023';
    end if;
  end if;

  insert into public.profiles (id, role, display_name, avatar_color)
  values (new.id, v_role, private.format_display_name(v_name, false),
          colors[1 + floor(random() * array_length(colors, 1))::int]);
  insert into public.private_details (user_id, full_name, birth_year)
  values (new.id, v_name, v_by);
  return new;
end;
$$;

-- A birth year can't be in the future, nor make a worker younger than 15.
create or replace function private.private_details_guard()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
declare
  v_role text;
  v_year int;
begin
  if current_user in ('anon', 'authenticated') then
    if tg_op = 'UPDATE' then
      if new.user_id is distinct from old.user_id then
        raise exception 'private_details.user_id cannot change' using errcode = '42501';
      end if;
      if old.birth_year is not null and (new.birth_year is null or new.birth_year < old.birth_year) then
        raise exception 'birth_year can only be corrected to a later year' using errcode = '42501';
      end if;
    end if;
    if new.birth_year is not null
       and (tg_op = 'INSERT' or new.birth_year is distinct from old.birth_year) then
      select role into v_role from public.profiles where id = new.user_id;
      v_year := private.prague_year();
      if new.birth_year > v_year
         or (v_role = 'worker' and v_year - new.birth_year - 1 < 15) then
        raise exception 'workers must be at least 15 years old' using errcode = '42501';
      end if;
    end if;
  end if;
  return new;
end;
$$;
