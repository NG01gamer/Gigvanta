-- Emails go by the youngest birth year, not only the oldest
--
-- private.email_adult (20261216000100_email_sending.sql) read only
-- private.may_be_minor, which keeps the oldest birth year ever given
-- (private.birth_year_floor: it stops an adult from passing as a minor in a
-- chat). A worker may correct their birth year to a later one, and then the
-- app counts them as under 18 (private.is_minor, private.worker_max_age) while
-- the oldest year still says adult. Their emails then carried the sender's
-- name, alert emails listed job titles, and message emails had no safety line.
--
-- Now an email counts its recipient as adult only when both the oldest and
-- the current birth year say 18 or over, and a message email carries the
-- safety line when either says under 18. private.may_be_minor itself is
-- unchanged (account deletion and the contact rules rely on its meaning).

-- True when the account's birth year says 18 or over: the oldest year given
-- and the current one. No birth year (an employer's account) is not adult.
create or replace function private.email_adult(p_user uuid)
returns boolean
language sql stable
set search_path = ''
as $$
  select exists (select 1 from private.birth_year_floor f where f.user_id = p_user)
         and not private.may_be_minor(p_user)
         and not private.is_minor(p_user);
$$;

revoke all on function private.email_adult(uuid) from public, anon, authenticated;

-- The minute job: as in 20261217000500_search_alerts.sql, but a message email
-- carries the safety line when the oldest or the current birth year says
-- under 18 (private.may_be_minor or private.is_minor). As there: the
-- notification emails as in 20261216000100_email_sending.sql, then the alert
-- emails due at p_now, in the same batch, in the room the quota leaves after
-- the notification emails of the same run less alerts_keep (the share kept
-- for the notification emails still to come that day).
-- A batch's request body stays under 60,000 bytes: pg_net (0.14.x) stops
-- sending a body after its first 64 KB, so a bigger batch never reaches
-- Resend and fails after its retries. An email that would make it bigger is
-- left for the next minute's run, and so is everything after it (alerts
-- first, as they come last); one email alone always goes.
create or replace function private.email_run(p_now timestamptz default now())
returns jsonb
language plpgsql volatile
set search_path = ''
as $$
declare
  v_collect jsonb;
  v_missing text[];
  v_quota   int;
  v_limit   int;
  v_batch   uuid;
  v_payload jsonb := '[]';
  v_users   uuid[] := '{}';
  v_email   uuid;
  v_mail    jsonb;
  v_taken   int := 0;
  v_seen    int := 0;
  v_more    boolean := false;
  v_room    int;
  v_began   timestamptz;
  v_alert   jsonb;
  v_adult   boolean;
  v_full    boolean := false;
  d         record;
  a         record;
begin
  if not pg_try_advisory_xact_lock(2026121600) then
    raise notice 'Email run skipped: another run is still going.';
    return jsonb_build_object('busy', true);
  end if;

  v_collect := private.email_collect(p_now);
  if (v_collect ->> 'posted')::boolean then
    return jsonb_build_object('busy', false, 'collected', (v_collect ->> 'collected')::int, 'sent', 0,
                              'missing', to_jsonb(private.email_missing(p_now)));
  end if;

  v_missing := private.email_missing(p_now);
  if cardinality(v_missing) > 0 then
    raise notice 'Emails not sent: %', array_to_string(v_missing, '; ');
    return jsonb_build_object('busy', false, 'collected', (v_collect ->> 'collected')::int, 'sent', 0,
                              'missing', to_jsonb(v_missing));
  end if;

  v_quota := private.email_quota_left(p_now);
  v_limit := least(100, coalesce(v_quota, 100));
  if v_limit > 0 then
    insert into private.email_batches (created_at) values (p_now) returning id into v_batch;
    -- One row more than the room, to know whether email_due has more.
    for d in select * from private.email_due(p_now) limit v_limit + 1 loop
      if v_seen = v_limit then
        v_more := true;
        exit;
      end if;
      v_seen := v_seen + 1;
      -- One email that can't be written is recorded as failed (so it is not
      -- planned again) and left out; the others still go.
      begin
        v_mail := private.email_compose(
          private.email_address(d.user_id), d.grp,
          (select p.role from public.profiles p where p.id = d.user_id),
          private.email_items_for(d.user_id, d.notification_ids),
          private.may_be_minor(d.user_id) or private.is_minor(d.user_id), d.user_id);
      exception when others then
        v_mail := null;
        raise notice 'Email for one group not written (%).', sqlstate;
      end;
      if v_mail is not null and private.email_batch_full(v_payload, v_mail) then
        v_full := true;
        exit;
      end if;
      insert into private.emails (user_id, grp, item_count, state, error, batch_id, batch_index, created_at,
                                  updated_at)
      values (d.user_id, d.grp, cardinality(d.notification_ids),
              case when v_mail is null then 'failed' else 'sending' end,
              case when v_mail is null then 'compose' end,
              case when v_mail is not null then v_batch end,
              case when v_mail is not null then jsonb_array_length(v_payload) end,
              p_now, now())
      returning id into v_email;
      insert into private.email_items (notification_id, email_id)
      select unnest(d.notification_ids), v_email;
      if v_mail is not null then
        v_payload := v_payload || jsonb_build_array(v_mail);
        v_users := v_users || d.user_id;
        -- Only an email that goes takes the quota's room.
        v_taken := v_taken + 1;
      end if;
    end loop;
    -- Then the alert emails, once every notification email due has been
    -- planned (a failed one's room goes to alerts only then), in the room that
    -- is left above alerts_keep: they are the first to wait when the quota runs
    -- low. People are checked one at a time, in turn, until the room or the
    -- batch is full, 50 people were checked or 5 seconds have passed; whoever
    -- has nothing new is noted, so they are not checked again that day.
    v_room := case when v_more or v_full then 0
                   else least(v_limit - v_taken,
                              v_quota - v_taken - (select c.alerts_keep from private.email_config c where c.id)) end;
    v_began := clock_timestamp();
    for a in select * from private.email_alerts_due(p_now) limit 50 loop
      exit when v_room <= 0 or clock_timestamp() - v_began > interval '5 seconds';
      v_alert := private.email_alert_searches(p_now, a.user_id);
      if v_alert is null then
        insert into private.alert_checks (user_id, checked_at) values (a.user_id, p_now)
        on conflict (user_id) do update set checked_at = excluded.checked_at;
        continue;
      end if;
      v_adult := private.email_adult(a.user_id);
      begin
        v_mail := private.email_compose_alerts(private.email_address(a.user_id), a.user_id, v_adult, v_alert);
      exception when others then
        v_mail := null;
        raise notice 'Alert email not written (%).', sqlstate;
      end;
      if v_mail is not null and private.email_batch_full(v_payload, v_mail) then
        exit;
      end if;
      insert into private.emails (user_id, grp, item_count, state, error, batch_id, batch_index, created_at,
                                  updated_at)
      values (a.user_id, 'alerts',
              case when v_adult
                   then (select coalesce(sum(jsonb_array_length(x -> 'shown')), 0)
                           from jsonb_array_elements(v_alert) x)
                   else (select count(distinct j)
                           from jsonb_array_elements(v_alert) x
                          cross join jsonb_array_elements_text(x -> 'job_ids') j) end,
              case when v_mail is null then 'failed' else 'sending' end,
              case when v_mail is null then 'compose' end,
              case when v_mail is not null then v_batch end,
              case when v_mail is not null then jsonb_array_length(v_payload) end,
              p_now, now())
      returning id into v_email;
      insert into private.email_alert_items (email_id, search_id, job_ids, shown, cutoff)
      select v_email, (x ->> 'search_id')::uuid,
             array(select j::uuid from jsonb_array_elements_text(x -> 'job_ids') with ordinality e(j, o) order by o),
             case when v_adult
                  then array(select j::uuid from jsonb_array_elements_text(x -> 'shown') with ordinality e(j, o)
                              order by o)
                  else '{}' end,
             (x ->> 'cutoff')::timestamptz
        from jsonb_array_elements(v_alert) x;
      if v_mail is not null then
        v_payload := v_payload || jsonb_build_array(v_mail);
        v_users := v_users || a.user_id;
      end if;
      v_room := v_room - 1;
    end loop;
    if jsonb_array_length(v_payload) = 0 then
      delete from private.email_batches b where b.id = v_batch;
    else
      update private.email_batches b set payload = v_payload, user_ids = v_users where b.id = v_batch;
      perform private.email_post(v_batch, p_now);
    end if;
  end if;

  return jsonb_build_object('busy', false, 'collected', (v_collect ->> 'collected')::int,
                            'sent', jsonb_array_length(v_payload), 'missing', '[]'::jsonb);
end;
$$;

revoke all on function private.email_run(timestamptz) from public, anon, authenticated;
