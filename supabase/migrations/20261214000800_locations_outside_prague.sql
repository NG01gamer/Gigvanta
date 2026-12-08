-- Jobs outside Prague and online.
--
-- A job's location was one of Praha 1-10. It can now also be one of thirteen
-- other Czech cities, "Jinde v ČR" (elsewhere in Czechia) or "Online". The
-- values are stored as they read, so apps released before this change show
-- them as they are. Those apps only offer Praha 1-10, and their jobs keep
-- working unchanged.
--
-- An Online job is always remote: a trigger ticks `remote` for it, so an app
-- that sends remote = false with Online isn't refused, and a check makes sure
-- no row is ever Online and in person.
--
-- Both checks are NOT VALID, as the one they replace: rows from before them
-- are kept as they are, and new and edited rows are checked.
-- An older row that is Online but not remote becomes remote the next time it
-- is changed in any way.

alter table public.jobs drop constraint if exists jobs_location_canonical;
alter table public.jobs add constraint jobs_location_canonical check (
  location ~ '^Praha ([1-9]|10)$'
  or location in (
    'Brno', 'Ostrava', 'Plzeň', 'Liberec', 'Olomouc', 'České Budějovice', 'Hradec Králové',
    'Ústí nad Labem', 'Pardubice', 'Zlín', 'Jihlava', 'Karlovy Vary', 'Kladno',
    'Jinde v ČR', 'Online'
  )
) not valid;

create or replace function private.jobs_online_remote()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if new.location = 'Online' then
    new.remote := true;
  end if;
  return new;
end;
$$;

revoke all on function private.jobs_online_remote() from public, anon, authenticated;

-- On every insert and update (not only of location and remote), so an edit of
-- any other field also keeps an Online job remote.
drop trigger if exists jobs_online_remote on public.jobs;
create trigger jobs_online_remote before insert or update on public.jobs
  for each row execute function private.jobs_online_remote();

alter table public.jobs drop constraint if exists jobs_online_is_remote;
alter table public.jobs add constraint jobs_online_is_remote
  check (location <> 'Online' or remote) not valid;
