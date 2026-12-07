-- Gigvanta: the youth-safety rules catch up on what was there before them.
--
-- Two rules from 20261211000000_youth_safety.sql only run when a row is
-- written: three reporters of an account (or its messages) limit it from
-- messaging anyone under 18 (in the reports trigger), and a block closes the
-- open applications between the two people (in the blocked_users trigger).
-- Reports and blocks made before that migration was deployed never ran them,
-- so an account production already had three reports about stayed free to
-- write to young people until someone reported it again, and an old block
-- left its applications open. Earlier migrations are deployed and left
-- untouched; this runs both rules once over the existing rows.
--
-- An account with any restriction row is left as it is, so a limit a
-- moderator lifted stays lifted. Running this again changes nothing.

create or replace function private.safety_rules_catch_up()
returns void
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
declare
  v_user uuid;
  v_block record;
begin
  for v_user in
    select p.id from public.profiles p
     where not exists (select 1 from private.account_restrictions r where r.user_id = p.id)
       and private.account_reporters(p.id) >= 3
  loop
    perform private.restrict_account(v_user, 'reports');
  end loop;

  -- As private.blocked_users_close_applications(), without notifications.
  perform set_config('gigvanta.closing_for_block', 'on', true);
  for v_block in select blocker_id, blocked_id from public.blocked_users where not deleted loop
    update public.applications a set status = 'withdrawn'
      from public.jobs j
     where j.id = a.job_id and a.worker_id = v_block.blocker_id and j.employer_id = v_block.blocked_id
       and a.status in ('pending', 'accepted');
    update public.applications a set status = 'rejected'
      from public.jobs j
     where j.id = a.job_id and a.worker_id = v_block.blocked_id and j.employer_id = v_block.blocker_id
       and a.status in ('pending', 'accepted');
  end loop;
  perform set_config('gigvanta.closing_for_block', 'off', true);
end;
$$;

revoke all on function private.safety_rules_catch_up() from public, anon, authenticated;

select private.safety_rules_catch_up();
