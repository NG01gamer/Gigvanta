-- No email is ever too big for one request
--
-- pg_net (0.14.x) sends only the first 64 KB of a request body, so email_run
-- keeps each batch under 60,000 bytes (20261217000500_search_alerts.sql). But
-- it always let one email go alone, whatever its size, and nothing kept an
-- email small: a saved search's alert link holds every filter, percent-encoded,
-- and the email repeats it on every line in both languages. A search saved
-- through the API with 15 long filters made an alert email of over 140 KB.
-- Its request never fully reached Resend, timed out and was retried with the
-- same body for over an hour; each minute that posted a retry wrote no new
-- emails for anyone, and the person's alert failed again every day.
--
-- Now:
--   1. An alert's link holds only the filters Find work reads (q, cat, loc,
--      remote, dur, oneoff, exp, pay, min, age, when, fit, myskills); a link
--      that would still be over 600 bytes opens Saved searches instead.
--   2. email_run never writes an email that would make a request of over
--      60,000 bytes on its own (private.email_too_big). An alert email that
--      would is written again with every search linking to Saved searches; if
--      that is still too big, or a notification email is, it is recorded as
--      failed (error compose) and never posted, as an email that can't be
--      written was already.

-- Where a saved search's alert links: Find work with its filters, opened as
-- that search (which counts as opening it): '#/jobs?when=weekend%2Csummer&saved=<id>'.
-- Only the filters Find work reads; Saved searches when the link would be
-- over 600 bytes.
create or replace function private.email_search_link(p_search uuid, p_filters jsonb)
returns text
language sql immutable
set search_path = ''
as $$
  select case when octet_length(x.l) <= 600 then x.l else '#/saved?tab=searches' end
    from (select '#/jobs?'
                 || coalesce((select string_agg(private.email_query_text(f.key) || '=' || private.email_query_text(f.value),
                                                '&' order by f.o) || '&'
                                from jsonb_each_text(case when jsonb_typeof(p_filters) = 'object' then p_filters
                                                          else '{}' end) with ordinality f(key, value, o)
                               where f.key in ('q', 'cat', 'loc', 'remote', 'dur', 'oneoff', 'exp', 'pay', 'min', 'age',
                                               'when', 'fit', 'myskills')), '')
                 || 'saved=' || p_search as l) x;
$$;

revoke all on function private.email_search_link(uuid, jsonb) from public, anon, authenticated;

-- True when p_mail alone would make a batch's request body ('[' || p_mail ||
-- ']') of over 60,000 bytes.
create or replace function private.email_too_big(p_mail jsonb)
returns boolean
language sql immutable
set search_path = ''
as $$
  select octet_length(p_mail::text) + 2 > 60000;
$$;

revoke all on function private.email_too_big(jsonb) from public, anon, authenticated;

-- True when p_mail would take a batch's request body (p_payload as JSON
-- text, ", " between emails) past 60,000 bytes; never for the first email,
-- which email_run only writes when it fits alone (private.email_too_big).
create or replace function private.email_batch_full(p_payload jsonb, p_mail jsonb)
returns boolean
language sql immutable
set search_path = ''
as $$
  select jsonb_array_length(p_payload) > 0
     and octet_length(p_payload::text) + 2 + octet_length(p_mail::text) > 60000;
$$;

revoke all on function private.email_batch_full(jsonb, jsonb) from public, anon, authenticated;

-- The minute job: as in 20261219000000_email_minor_current_year.sql, but no
-- email is written that would be too big for a request on its own
-- (private.email_too_big): an alert email is then written again with every
-- search linking to Saved searches, and an email still too big is recorded as
-- failed (error compose) and never posted. As there: the notification emails
-- as in 20261216000100_email_sending.sql, then the alert
-- emails due at p_now, in the same batch, in the room the quota leaves after
-- the notification emails of the same run less alerts_keep (the share kept
-- for the notification emails still to come that day).
-- A batch's request body stays under 60,000 bytes: pg_net (0.14.x) stops
-- sending a body after its first 64 KB, so a bigger batch never reaches
-- Resend and fails after its retries. An email that would make it bigger is
-- left for the next minute's run, and so is everything after it (alerts
-- first, as they come last); one email alone always fits.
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
        if private.email_too_big(v_mail) then
          raise exception 'email too big' using errcode = '54000';
        end if;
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
        -- Too big for a request: the same email, every search linking to Saved searches.
        if private.email_too_big(v_mail) then
          v_mail := private.email_compose_alerts(private.email_address(a.user_id), a.user_id, v_adult,
                      (select jsonb_agg(e.x || jsonb_build_object('link', '#/saved?tab=searches') order by e.o)
                         from jsonb_array_elements(v_alert) with ordinality e(x, o)));
        end if;
        if private.email_too_big(v_mail) then
          raise exception 'email too big' using errcode = '54000';
        end if;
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
