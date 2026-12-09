-- When a worker is free.
--
-- private_details.availability: the parts of the week the person is usually
-- free, as codes <day>-<part>, day mon..sun, part am (06-12), pm (12-17) or
-- eve (17-22). Null means never set; an empty array means set, with nothing
-- ticked. A plain list (one dimension, counted from 1) of at most the 21
-- codes, each once.
--
-- private_details is readable only by its owner (RLS), and the functions that
-- read it for others select named columns only, never this one; the website
-- uses it only to filter jobs for its owner. It is part of the owner's data
-- download (export_my_data returns the whole row) and is deleted with the
-- account.
--
-- The check runs for every writer (owner, operator, server): 400, 23514,
-- hint bad_availability.
--
-- Safe to run twice.

alter table public.private_details add column if not exists availability text[];

create or replace function private.private_details_availability_check()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.availability is not null
     and (coalesce(array_ndims(new.availability), 1) <> 1
          or coalesce(array_lower(new.availability, 1), 1) <> 1
          or cardinality(new.availability) > 21
          or exists (select 1 from unnest(new.availability) c
                      where c is null
                         or c !~ '^(mon|tue|wed|thu|fri|sat|sun)-(am|pm|eve)$')
          or (select count(distinct c) from unnest(new.availability) c) <> cardinality(new.availability)) then
    raise exception using errcode = '23514', hint = 'bad_availability',
      message = 'private_details.availability: each of mon..sun with -am, -pm or -eve, at most once';
  end if;
  return new;
end;
$$;

revoke all on function private.private_details_availability_check() from public, anon, authenticated;

drop trigger if exists private_details_availability_check on public.private_details;
create trigger private_details_availability_check
  before insert or update on public.private_details
  for each row execute function private.private_details_availability_check();

notify pgrst, 'reload schema';
