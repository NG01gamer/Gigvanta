-- Gaps in the listing rules, the review of new employers' listings, signed-out
-- support and company verification
--
-- 1. Listing text: a character or word is counted as a reader sees it.
--    Invisible characters (U+200B-U+200D, U+2060, U+FEFF, U+00AD) are left
--    out and every run of white space counts as one space, so the 120 and 8
--    character minimums can't be met with spaces; only words of at least 2
--    letters count toward the 20-word and 2-word minimums.
--    (private.listing_chars, private.listing_text_problem)
-- 2. Pay: an hourly job without an end (every week with no until date, or
--    flexible) must pay the newest known minimum wage, as it may run into a
--    year whose rate is higher (private.listing_wage_day). A fixed pay for a
--    job with times (one day, a run of dates, every week) must be at least
--    the minimum wage for one shift: the rate times the shift's hours,
--    rounded up to whole Kč (private.listing_fixed_min,
--    private.listing_pay_problem with the times).
-- 3. A new job from an app that doesn't know these rules is not refused.
--    The released desktop apps (1.2, 1.3) delete their own copy of a job
--    whose insert is refused and show a generic sentence, so the text was
--    lost. Now an insert (open or closed) that breaks the rules is saved as
--    a draft, and the employer gets a notice (kind `listing_quality`, title
--    "Job saved as a draft", never the job's title) that says what to fix;
--    the app pulls the draft back. The website asks for the refusal instead
--    (Prefer: listing=strict) and gets the hint, as before. Edits keep
--    raising: the released apps then only revert the change.
--    (private.listing_problem, private.listing_check, private.jobs_text_quality)
-- 4. The review of new employers' listings:
--    * rpc/mod_listing_queue gives each job's `version` (a hash of what the
--      moderator reads), and rpc/mod_decide_listing needs it back as p_seen:
--      a job changed since the moderator loaded it (or a call without it) is
--      refused with hint listing_changed, and the website reloads the card.
--    * An approved listing a moderator reviewed goes back to `pending` when
--      its title, description, schedule or pay changes, while the employer
--      has fewer than trusted_after other approved listings: so the first
--      listing can't be rewritten after its approval.
--    * A draft held while the employer was new goes live once published if
--      the employer is trusted by then.
--    (private.listing_version, public.mod_listing_queue,
--    public.mod_decide_listing, private.listing_reheld, private.jobs_review_hold)
-- 5. Signed-out support: the shared hourly cap (anon_per_hour) counts only
--    requests the staff can see (bot check passed, or not checked), so
--    requests whose token hasn't been checked, or failed, can't use it up.
--    Waiting ones have their own, larger cap (anon_pending_per_hour, 300).
--    The network address is Cloudflare's cf-connecting-ip, else the last
--    address of x-forwarded-for (the one the gateway added), never the first
--    (which the sender writes). A full shared cap is refused with hint
--    support_busy, and the website shows the contact address
--    (rpc/suspension_contact) to write to instead.
--    (private.support_client_ip, public.submit_support_request)
-- 6. Company verification: ARES shows that a company exists, not that the
--    person asking acts for it. Approving a company now needs p_link, how
--    the moderator confirmed that link: `business_email`, the only one (the
--    moderator wrote to the request's business email, on the company's own
--    domain, and the person answered from it; none, or a free mailbox such
--    as gmail.com or seznam.cz, is refused with hint
--    company_email_not_business); without it, hint company_link_needed.
--    Gigvanta has no data box (datová schránka) of its own and the website
--    sends no code, so neither is offered. And
--    p_registered_name, the name in the register (2 to 200 characters, hint
--    registered_name_needed), which the "Verified company" badge shows
--    instead of the name the employer typed. The log keeps both in details.
--    (public.mod_decide_verification, now 7 arguments)
--
-- Redefined from their newest bodies: private.listing_chars,
-- private.listing_text_problem, private.listing_wage_day,
-- private.listing_pay_problem, private.listing_check and
-- private.jobs_text_quality (20261229000000_listing_quality.sql);
-- private.jobs_review_hold, public.mod_listing_queue and
-- public.mod_decide_listing (20261229000100_listing_review.sql);
-- private.support_client_ip and public.submit_support_request
-- (20261229000200_support.sql); public.mod_decide_verification
-- (20261214000200_verification_decisions.sql). The old signatures of
-- mod_decide_listing and mod_decide_verification are dropped (a call by name
-- with the old arguments reaches the new one).
--
-- Safe to run twice.

-- -----------------------------------------------------------------------------
-- 1. Listing text
-- -----------------------------------------------------------------------------

-- As in 20261229000000_listing_quality.sql; characters as a reader sees
-- them: invisible ones left out (private.listing_visible), each run of white
-- space one space, none at the ends.
create or replace function private.listing_chars(p_text text)
returns int
language sql immutable security definer
set search_path = ''
as $$
  select char_length(btrim(regexp_replace(translate(coalesce(p_text, ''), U&'\200B\200C\200D\2060\FEFF\00AD', ''),
                                          '[ ' || private.filter_space() || ']+', ' ', 'g'),
                           private.filter_space()));
$$;

-- As in 20261229000000_listing_quality.sql; the minimums count words of at
-- least 2 letters.
create or replace function private.listing_text_problem(p_title text, p_description text)
returns text
language plpgsql immutable security definer
set search_path = ''
as $$
declare
  v_title   text[] := private.listing_tokens(p_title);
  v_tokens  text[] := private.listing_tokens(p_description);
  v_words   text[];
  v_n       int;
  v_long    int;
  v_distinct int;
  v_joined  text;
  v_most    int;
  v_k       int;
  v_i       int;
  v_left    int := 0;
begin
  if private.listing_chars(p_title) < 8
     or (select count(*) from unnest(v_title) t where t ~ '[[:alpha:]].*[[:alpha:]]') < 2 then
    return 'job_title_short';
  end if;

  select coalesce(array_agg(t order by n), '{}') into v_words
    from unnest(v_tokens) with ordinality as u(t, n) where t ~ '[[:alpha:]]';
  v_n := cardinality(v_words);
  select count(*) into v_long from unnest(v_words) t where t ~ '[[:alpha:]].*[[:alpha:]]';
  if private.listing_chars(p_description) < 120 or v_long < 20 then
    return 'job_description_short';
  end if;

  -- The same few words over and over.
  select count(distinct t) into v_distinct from unnest(v_words) t;
  if v_distinct < 10 or v_distinct * 4 < v_n then
    return 'job_description_repetitive';
  end if;
  -- One letter or digit for more than 30 % of them, or a letter six times in a row.
  v_joined := array_to_string(v_tokens, '');
  select max(c) into v_most
    from (select count(*) as c from regexp_split_to_table(v_joined, '') ch group by ch) s;
  if v_most * 10 > char_length(v_joined) * 3 or private.fold(p_description) ~ '([[:alpha:]])\1{5}' then
    return 'job_description_repetitive';
  end if;
  -- The title over again: with each time it appears taken out, fewer than 12 words are left.
  v_k := cardinality(v_title);
  v_i := 1;
  while v_i <= cardinality(v_tokens) loop
    if v_tokens[v_i:v_i + v_k - 1] = v_title then
      v_i := v_i + v_k;
    else
      if v_tokens[v_i] ~ '[[:alpha:]]' then
        v_left := v_left + 1;
      end if;
      v_i := v_i + 1;
    end if;
  end loop;
  if v_left < 12 then
    return 'job_description_repetitive';
  end if;
  return null;
end;
$$;

-- -----------------------------------------------------------------------------
-- 2. Pay
-- -----------------------------------------------------------------------------

-- As in 20261229000000_listing_quality.sql; a job without an end (every week
-- without an until date, flexible) takes the newest known rate ('infinity').
create or replace function private.listing_wage_day(p_kind text, p_start date, p_end date, p_today date)
returns date
language sql immutable
set search_path = ''
as $$
  select case
    when p_kind = 'flexible' or (p_kind = 'weekly' and p_end is null) then 'infinity'::date
    else greatest(p_today, coalesce(case p_kind
                                      when 'once' then p_start
                                      when 'dates' then p_end
                                      when 'weekly' then p_end
                                    end, p_today))
  end;
$$;

-- The least fixed pay for a job with times: the minimum wage of its wage
-- day for one shift, rounded up to whole Kč; null without times or a rate.
create or replace function private.listing_fixed_min(p_kind text, p_start date, p_end date, p_start_time time,
                                                     p_end_time time, p_today date)
returns numeric
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_min numeric;
begin
  if p_kind not in ('once', 'dates', 'weekly') or p_start_time is null or p_end_time is null then
    return null;
  end if;
  select w.czk into v_min from private.min_hourly_wage_on(private.listing_wage_day(p_kind, p_start, p_end, p_today)) w;
  if v_min is null then
    return null;
  end if;
  return ceil(round(v_min * 100) * private.shift_minutes(p_start_time, p_end_time) / 6000.0);
end;
$$;

-- job_pay_unrealistic or null: hourly pay under the minimum wage of the
-- job's wage day or over the hourly cap; a fixed pay over its cap, or under
-- the minimum wage for one shift of a job with times.
create or replace function private.listing_pay_problem(p_type text, p_payment numeric, p_kind text, p_start date,
                                                       p_end date, p_today date, p_hourly_max numeric,
                                                       p_fixed_max numeric, p_start_time time, p_end_time time)
returns text
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_min numeric;
begin
  if p_type = 'hourly' then
    select w.czk into v_min
      from private.min_hourly_wage_on(private.listing_wage_day(p_kind, p_start, p_end, p_today)) w;
    if p_payment < v_min or p_payment > p_hourly_max then
      return 'job_pay_unrealistic';
    end if;
  elsif p_payment > p_fixed_max
        or p_payment < private.listing_fixed_min(p_kind, p_start, p_end, p_start_time, p_end_time, p_today) then
    return 'job_pay_unrealistic';
  end if;
  return null;
end;
$$;

-- The older form, without the times (no fixed minimum).
create or replace function private.listing_pay_problem(p_type text, p_payment numeric, p_kind text, p_start date,
                                                       p_end date, p_today date, p_hourly_max numeric,
                                                       p_fixed_max numeric)
returns text
language sql stable security definer
set search_path = ''
as $$
  select private.listing_pay_problem(p_type, p_payment, p_kind, p_start, p_end, p_today, p_hourly_max, p_fixed_max,
                                     null::time, null::time);
$$;

-- -----------------------------------------------------------------------------
-- 3. The check: a problem, a refusal, or a draft
-- -----------------------------------------------------------------------------

-- The first problem as {hint, message}, or null. p_old is null for an
-- insert. As listing_check in 20261229000000_listing_quality.sql, with the
-- fixed minimum.
create or replace function private.listing_problem(p_new public.jobs, p_old public.jobs)
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  r        private.listing_rules;
  v_all    boolean := p_old.id is null or p_old.status = 'draft';
  v_text   boolean;
  v_when   boolean;
  v_pay    boolean;
  v_hint   text;
  v_today  date := private.prague_today();
  v_day    date;
  v_from   date;
  v_min    numeric;
  v_fixed  numeric;
  v_msg    text;
begin
  select * into r from private.listing_rules where id;
  if not found or not r.checks_on or p_new.status not in ('open', 'closed') then
    return null;
  end if;
  v_text := v_all or (p_new.title, p_new.description) is distinct from (p_old.title, p_old.description);
  -- "Schedule details" is the schedule of a flexible job.
  v_when := v_all
            or (p_new.schedule_kind, p_new.start_date, p_new.end_date, p_new.weekdays, p_new.start_time,
                p_new.end_time)
               is distinct from
               (p_old.schedule_kind, p_old.start_date, p_old.end_date, p_old.weekdays, p_old.start_time,
                p_old.end_time)
            or (p_new.schedule_kind = 'flexible' and p_new.duration is distinct from p_old.duration);
  v_pay := v_all or v_when
           or (p_new.payment_type, p_new.payment) is distinct from (p_old.payment_type, p_old.payment);

  if v_text then
    v_hint := private.listing_text_problem(p_new.title, p_new.description);
    if v_hint = 'job_title_short' then
      return jsonb_build_object('hint', v_hint, 'message',
        'The title is too short: use at least 8 characters and 2 words that say what the work is.');
    elsif v_hint = 'job_description_short' then
      return jsonb_build_object('hint', v_hint, 'message',
        'The description is too short: write at least 120 characters and 20 words about the tasks, '
        'the place, who the job suits and what to bring.');
    elsif v_hint = 'job_description_repetitive' then
      return jsonb_build_object('hint', v_hint, 'message',
        'The description repeats itself or the title: describe the tasks, the place, who the job '
        'suits and what to bring.');
    end if;
  end if;

  if v_when then
    v_hint := private.listing_schedule_problem(p_new.schedule_kind, p_new.start_date, p_new.end_date,
                                               p_new.weekdays, p_new.start_time, p_new.end_time, p_new.duration,
                                               p_new.min_age, r.adult_week_hours);
    if v_hint = 'job_schedule_incomplete' then
      return jsonb_build_object('hint', v_hint, 'message',
        'Say when the work is: the date or the days with start and end times, or for a flexible job '
        'how much time it takes. Older versions of the app can''t do this: update the app, or post '
        'the job on gigvanta.eu.');
    elsif v_hint = 'job_schedule_unrealistic' then
      return jsonb_build_object('hint', v_hint, 'message',
        format('A job can ask for at most %s hours of work in any 7 days.', r.adult_week_hours));
    end if;
  end if;

  if v_pay and private.listing_pay_problem(p_new.payment_type, p_new.payment, p_new.schedule_kind,
                                           p_new.start_date, p_new.end_date, v_today, r.hourly_max, r.fixed_max,
                                           p_new.start_time, p_new.end_time) is not null then
    v_day := private.listing_wage_day(p_new.schedule_kind, p_new.start_date, p_new.end_date, v_today);
    select w.valid_from, w.czk into v_from, v_min from private.min_hourly_wage_on(v_day) w;
    if p_new.payment_type = 'hourly' then
      if v_min is not null and p_new.payment < v_min then
        v_msg := format('Hourly pay must be at least %s Kč, the Czech minimum wage from %s.',
                        to_char(v_min, 'FM999990.00'), private.listing_day_text(v_from));
      elsif p_new.payment > r.hourly_max then
        v_msg := format('Hourly pay can be at most %s Kč.', to_char(r.hourly_max, 'FM999999990'));
      end if;
    elsif p_new.payment > r.fixed_max then
      v_msg := format('A fixed pay can be at most %s Kč.', to_char(r.fixed_max, 'FM999999990'));
    else
      v_fixed := private.listing_fixed_min(p_new.schedule_kind, p_new.start_date, p_new.end_date,
                                           p_new.start_time, p_new.end_time, v_today);
      v_msg := format('A fixed pay must be at least %s Kč: the Czech minimum wage of %s Kč an hour for one '
                      'shift of %s hours.', to_char(v_fixed, 'FM999999990'), to_char(v_min, 'FM999990.00'),
                      rtrim(rtrim(to_char(private.shift_minutes(p_new.start_time, p_new.end_time) / 60.0, 'FM990.00'), '0'), '.'));
    end if;
    if v_msg is not null then
      return jsonb_build_object('hint', 'job_pay_unrealistic', 'message', v_msg);
    end if;
  end if;
  return null;
end;
$$;

-- As in 20261229000000_listing_quality.sql; the checks moved to
-- private.listing_problem, which this raises: the first problem (400, 23514,
-- its hint); returns nothing.
create or replace function private.listing_check(p_new public.jobs, p_old public.jobs)
returns void
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_p jsonb := private.listing_problem(p_new, p_old);
begin
  if v_p is not null then
    raise exception using errcode = '23514', hint = v_p ->> 'hint', message = v_p ->> 'message';
  end if;
end;
$$;

-- Whether the request asked for refusals (Prefer: listing=strict), as the
-- website does.
create or replace function private.listing_strict()
returns boolean
language plpgsql stable
set search_path = ''
as $$
declare
  v_prefer text;
begin
  begin
    v_prefer := nullif(current_setting('request.headers', true), '')::json ->> 'prefer';
  exception when others then
    return false;
  end;
  return coalesce(v_prefer ~* '(^|[,[:space:]])listing=strict($|[,;[:space:]])', false);
end;
$$;

-- The notice for a new job saved as a draft: what to fix, never the title.
-- Only for the caller's own job.
create or replace function private.listing_draft_notice(p_employer uuid, p_job uuid, p_message text)
returns void
language plpgsql volatile security definer
set search_path = ''
as $$
begin
  if p_employer is null or p_employer is distinct from auth.uid() then
    return;
  end if;
  perform private.notify(p_employer, 'listing_quality', 'Job saved as a draft',
                         'Your new job was saved as a draft, so nobody else sees it yet. ' || p_message
                         || ' Change it in My jobs, Drafts, then publish it.', p_job);
end;
$$;

-- As in 20261229000000_listing_quality.sql. A new job that breaks the rules
-- is saved as a draft with a notice, unless the request asked for the
-- refusal; an edit is refused.
create or replace function private.jobs_text_quality()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_p jsonb;
begin
  if current_user in ('anon', 'authenticated') then
    if tg_op = 'INSERT' and new.status in ('open', 'closed') and not private.listing_strict() then
      v_p := private.listing_problem(new, null);
      if v_p is not null then
        new.status := 'draft';
        perform private.listing_draft_notice(new.employer_id, new.id, v_p ->> 'message');
      end if;
    else
      perform private.listing_check(new, case when tg_op = 'UPDATE' then old end);
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists jobs_text_quality on public.jobs;
create trigger jobs_text_quality before insert or update on public.jobs
  for each row execute function private.jobs_text_quality();

-- -----------------------------------------------------------------------------
-- 4. The review of new employers' listings
-- -----------------------------------------------------------------------------

-- What a moderator reads of a job, as a hash.
create or replace function private.listing_version(j public.jobs)
returns text
language sql immutable
set search_path = ''
as $$
  select md5(jsonb_build_array(j.title, j.description, j.category, j.location, j.payment_type, j.payment,
                               j.duration, j.duration_kind, j.remote, j.skills, j.min_age, j.experience_level,
                               j.schedule_kind, j.start_date, j.end_date, j.weekdays, j.start_time,
                               j.end_time)::text);
$$;

-- Whether an approved job whose text, schedule or pay changed goes back to
-- the queue: a moderator approved it, and the employer has fewer than
-- trusted_after other approved listings (an admin, or the review off,
-- never).
create or replace function private.listing_reheld(p_job uuid, p_employer uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (select 1 from private.job_reviews r where r.job_id = p_job and r.decision = 'approve')
     and coalesce((select r.trusted_after from private.listing_rules r where r.id), 1) > 0
     and not private.is_admin(p_employer)
     and (select count(*) from public.jobs j
           where j.employer_id = p_employer and j.id <> p_job and j.review_state = 'approved' and not j.hidden)
         < coalesce((select r.trusted_after from private.listing_rules r where r.id), 1);
$$;

-- As in 20261229000100_listing_review.sql, and: a reviewed listing changed
-- while the employer isn't trusted without it goes back to the queue; a
-- held draft published by an employer trusted by then goes live.
create or replace function private.jobs_review_hold()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_changed boolean;
begin
  if current_user not in ('anon', 'authenticated') then
    return new;
  end if;
  if tg_op = 'INSERT' then
    new.review_state := case when private.employer_trusted(new.employer_id) then 'approved' else 'pending' end;
    new.review_reason := null;
    new.listed_at := null;
    return new;
  end if;

  new.review_state := old.review_state;
  new.review_reason := old.review_reason;
  new.listed_at := old.listed_at;
  v_changed := (new.title, new.description, new.duration, new.payment, new.payment_type, new.schedule_kind,
                new.start_date, new.end_date, new.weekdays, new.start_time, new.end_time)
               is distinct from
               (old.title, old.description, old.duration, old.payment, old.payment_type, old.schedule_kind,
                old.start_date, old.end_date, old.weekdays, old.start_time, old.end_time);
  -- Declined, then changed: back to the queue.
  if old.review_state = 'declined' and v_changed then
    new.review_state := 'pending';
    new.review_reason := null;
  end if;
  -- Approved by a moderator, then changed before the employer is trusted
  -- without it: back to the queue.
  if old.review_state = 'approved' and v_changed and private.listing_reheld(old.id, old.employer_id) then
    new.review_state := 'pending';
    new.review_reason := null;
  end if;
  -- A held draft published once the employer is trusted: it goes live now.
  if old.review_state = 'pending' and old.status = 'draft' and new.status = 'open'
     and private.employer_trusted(new.employer_id) then
    new.review_state := 'approved';
    new.listed_at := now();
  end if;
  -- An approved draft published: it goes live now.
  if new.review_state = 'approved' and old.status = 'draft' and new.status = 'open' and new.listed_at is null then
    new.listed_at := now();
  end if;
  return new;
end;
$$;

drop trigger if exists jobs_review_hold on public.jobs;
create trigger jobs_review_hold before insert or update on public.jobs
  for each row execute function private.jobs_review_hold();

-- As in 20261229000100_listing_review.sql, with each job's `version`.
create or replace function public.mod_listing_queue()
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
    select jsonb_agg(jsonb_build_object(
             'id', j.id, 'title', j.title, 'description', j.description, 'category', j.category,
             'location', j.location, 'payment_type', j.payment_type, 'payment', j.payment,
             'duration', j.duration, 'duration_kind', j.duration_kind, 'remote', j.remote,
             'skills', j.skills, 'min_age', j.min_age, 'experience_level', j.experience_level,
             'schedule_kind', j.schedule_kind, 'start_date', j.start_date, 'end_date', j.end_date,
             'weekdays', j.weekdays, 'start_time', j.start_time, 'end_time', j.end_time,
             'created_at', j.created_at, 'updated_at', j.updated_at,
             'version', private.listing_version(j),
             'resubmitted', exists (select 1 from private.job_reviews x where x.job_id = j.id),
             'employer_id', j.employer_id, 'employer_name', p.display_name,
             'employer_created_at', coalesce(u.created_at, p.created_at),
             'employer_verification', p.verification,
             'verification_state', v.state, 'verification_kind', v.kind,
             'company_name', v.company_name, 'ico', v.ico, 'full_name', d.full_name,
             'other_jobs', (select count(*) from public.jobs o where o.employer_id = j.employer_id and o.id <> j.id),
             'suspended', private.is_suspended(j.employer_id),
             'restricted', private.is_restricted(j.employer_id))
           order by j.created_at, j.id)
      from (select * from public.jobs x
             where x.review_state = 'pending' and x.status = 'open' and x.employer_id <> v_me
             order by x.created_at, x.id
             limit 200) j
      join public.profiles p on p.id = j.employer_id
      left join auth.users u on u.id = j.employer_id
      left join public.employer_verifications v on v.user_id = j.employer_id
      left join public.private_details d on d.user_id = j.employer_id),
    '[]'::jsonb);
end;
$$;

drop function if exists public.mod_decide_listing(uuid, text, text);

-- As in 20261229000100_listing_review.sql; p_seen is the `version` the
-- moderator read (rpc/mod_listing_queue). A job changed since, or a call
-- without it, is refused with hint listing_changed.
create or replace function public.mod_decide_listing(p_job uuid, p_decision text, p_reason text default null,
                                                     p_seen text default null)
returns jsonb
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me     uuid := auth.uid();
  v_job    public.jobs%rowtype;
  v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  if p_decision is null or p_decision not in ('approve', 'decline') then
    raise exception 'the decision is approve or decline' using errcode = '22023', hint = 'bad_decision';
  end if;
  if p_decision = 'decline' and (v_reason is null or char_length(v_reason) > 500) then
    raise exception 'say why the listing is declined, in at most 500 characters'
      using errcode = '22023', hint = 'reason_needed';
  end if;
  if v_reason is not null and char_length(v_reason) > 500 then
    raise exception 'the note is at most 500 characters' using errcode = '22023', hint = 'reason_needed';
  end if;

  select * into v_job from public.jobs j where j.id = p_job for update;
  if not found or v_job.review_state <> 'pending' then
    raise exception 'this listing isn''t waiting for review' using errcode = '22023', hint = 'not_pending';
  end if;
  if v_job.employer_id = v_me then
    raise exception 'a moderator doesn''t review their own listing' using errcode = '42501', hint = 'own_case';
  end if;
  if p_seen is null or p_seen is distinct from private.listing_version(v_job) then
    raise exception 'the listing changed since you loaded it: read it again' using errcode = '22023',
      hint = 'listing_changed';
  end if;

  if p_decision = 'approve' then
    update public.jobs j
       set review_state = 'approved', review_reason = null, listed_at = now()
     where j.id = p_job;
  else
    update public.jobs j
       set review_state = 'declined', review_reason = v_reason
     where j.id = p_job;
  end if;

  insert into private.job_reviews (job_id, decided_by, decision, reason, title)
  values (p_job, v_me, p_decision, v_reason, v_job.title);

  -- No job title in the notice: the reason (declined) is the body.
  if p_decision = 'approve' then
    perform private.notify(v_job.employer_id, 'listing_review', 'Listing approved',
                           'A Gigvanta moderator approved your job. It is now visible on Gigvanta.', p_job);
  else
    perform private.notify(v_job.employer_id, 'listing_review', 'Listing not approved', v_reason, p_job);
  end if;

  return jsonb_build_object('id', p_job, 'review_state',
                            case when p_decision = 'approve' then 'approved' else 'declined' end);
end;
$$;

-- -----------------------------------------------------------------------------
-- 5. Signed-out support
-- -----------------------------------------------------------------------------

alter table private.support_settings add column if not exists anon_pending_per_hour int not null default 300;
alter table private.support_settings drop constraint if exists support_settings_anon_pending_per_hour_check;
alter table private.support_settings add constraint support_settings_anon_pending_per_hour_check
  check (anon_pending_per_hour >= 0);

-- The request an event was counted for (null: counted before this file).
alter table private.support_anon_events add column if not exists request_id uuid;
create index if not exists support_anon_events_request_idx on private.support_anon_events (request_id);

-- As in 20261229000200_support.sql: Cloudflare's address, else the last of
-- x-forwarded-for (the hop the gateway added; the first is whatever the
-- sender wrote), else x-real-ip.
create or replace function private.support_client_ip()
returns text
language plpgsql stable
set search_path = ''
as $$
declare
  v_h   json;
  v_xff text[];
begin
  begin
    v_h := nullif(current_setting('request.headers', true), '')::json;
  exception when others then
    return null;
  end;
  if v_h is null then return null; end if;
  v_xff := regexp_split_to_array(coalesce(v_h ->> 'x-forwarded-for', ''), '\s*,\s*');
  return coalesce(nullif(btrim(v_h ->> 'cf-connecting-ip'), ''),
                  nullif(btrim(v_xff[cardinality(v_xff)]), ''),
                  nullif(btrim(v_h ->> 'x-real-ip'), ''));
end;
$$;

-- As in 20261229000200_support.sql. The shared cap counts the requests staff
-- can see (passed or unchecked); waiting ones have their own cap, and both
-- refuse with hint support_busy.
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
  v_shown  int;
  v_wait   int;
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

  if private.support_turnstile_secret() is not null then
    if v_token is null or char_length(v_token) > 2048 then
      raise exception 'finish the check that you''re not a bot' using errcode = '22023', hint = 'support_bot_check';
    end if;
    v_bot := 'pending';
  else
    v_bot := 'unchecked';
    v_token := null;
  end if;

  -- One signed-out request at a time, so the counts hold.
  perform pg_advisory_xact_lock(hashtextextended('gigvanta:support:anon', 0));
  -- One sender: its network address and its email address, whatever became of the requests.
  if (v_ip_h is not null
      and (select count(*) from private.support_anon_events e
            where e.ip_hash = v_ip_h and e.at > clock_timestamp() - interval '1 hour') >= v_set.anon_per_ip_hour)
     or (select count(*) from private.support_anon_events e
          where e.email_hash = v_mail_h and e.at > clock_timestamp() - interval '1 day') >= v_set.per_email_day then
    raise exception using errcode = 'PT429', hint = 'rate_limit', detail = 'support',
      message = 'You''re sending a lot in a short time. Wait a little and it will go through.';
  end if;
  -- Everyone signed out together: the requests staff can see, and those waiting for the check.
  select count(*) filter (where r.id is null and e.request_id is null or r.bot_state in ('passed', 'unchecked')),
         count(*) filter (where r.bot_state = 'pending')
    into v_shown, v_wait
    from private.support_anon_events e
    left join private.support_requests r on r.id = e.request_id
   where e.at > clock_timestamp() - interval '1 hour';
  if (v_bot = 'unchecked' and v_shown >= v_set.anon_per_hour)
     or (v_bot = 'pending' and v_wait >= v_set.anon_pending_per_hour) then
    raise exception using errcode = 'PT429', hint = 'support_busy', detail = 'support',
      message = 'Many requests are arriving right now. Try again in an hour, or write to us by email.';
  end if;

  insert into private.support_requests (email, topic, message, lang, bot_state, bot_token, ip_hash)
  values (v_email, p_topic, v_msg, v_lang, v_bot, v_token, v_ip_h)
  returning id into v_id;
  insert into private.support_anon_events (ip_hash, email_hash, request_id) values (v_ip_h, v_mail_h, v_id);
  delete from private.support_anon_events e where e.at < clock_timestamp() - interval '2 days';
  return jsonb_build_object('ok', true);
end;
$$;

-- -----------------------------------------------------------------------------
-- 6. Company verification needs a link to the company
-- -----------------------------------------------------------------------------

-- Free mailboxes: an address there says nothing about a company.
create or replace function private.free_mail_domain(p_email text)
returns boolean
language sql immutable
set search_path = ''
as $$
  select lower(split_part(coalesce(p_email, ''), '@', 2)) = any (array[
    'gmail.com', 'googlemail.com', 'seznam.cz', 'email.cz', 'post.cz', 'spoluzaci.cz', 'centrum.cz', 'atlas.cz',
    'volny.cz', 'tiscali.cz', 'quick.cz', 'outlook.com', 'outlook.cz', 'hotmail.com', 'live.com', 'msn.com',
    'yahoo.com', 'icloud.com', 'me.com', 'proton.me', 'protonmail.com', 'gmx.com', 'gmx.net', 'aol.com',
    'zoho.com', 'mail.com', 'yandex.com']);
$$;

drop function if exists public.mod_decide_verification(uuid, text, text, text, boolean);

-- As in 20261214000200_verification_decisions.sql. A company is approved
-- only with p_link ('business_email': the moderator wrote to the business
-- email on the company's own domain and the person answered from it) and
-- p_registered_name (the name in the
-- business register, which the badge shows). A moderator whose own account
-- is restricted decides nothing (not_moderator), nor one too close to the
-- person (private.mod_conflict: blocked either way, reported by them, or
-- dealing with them; own_case): an admin, or another moderator, does.
-- Nor, for a moderator who isn't an admin, the request of someone who may be
-- under 18 or an employer who hasn't confirmed being 18 or over
-- (private.possibly_minor, private.employer_unconfirmed; not_pending, as
-- public.mod_verification_queue in 20261229000600_review_followups.sql
-- leaves it out): a reject reason is a free-text message to them.
create or replace function public.mod_decide_verification(p_user uuid, p_decision text, p_reason text default null,
                                                          p_legal_name text default null,
                                                          p_adult_confirmed boolean default false,
                                                          p_registered_name text default null,
                                                          p_link text default null)
returns text
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me     uuid := auth.uid();
  v_row    public.employer_verifications;
  v_reason text := nullif(btrim(p_reason), '');
  v_legal  text := nullif(regexp_replace(btrim(p_legal_name), '\s+', ' ', 'g'), '');
  v_reg    text := nullif(regexp_replace(btrim(p_registered_name), '\s+', ' ', 'g'), '');
  v_full   text;
  v_badge  text;
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  -- A moderator whose own account a moderator or an admin restricted
  -- (private.staff_restricted) decides nothing, as private.support_visible:
  -- an admin does.
  if private.staff_restricted(v_me) and not private.is_admin(v_me) then
    raise exception 'your account is restricted: an admin decides this' using errcode = '42501', hint = 'not_moderator';
  end if;
  if p_user is null or p_user = v_me then
    raise exception 'moderators can''t decide their own verification' using errcode = '42501', hint = 'own_case';
  end if;
  if not private.is_admin(v_me) and private.mod_conflict(v_me, p_user) then
    raise exception 'another moderator decides this one' using errcode = '42501', hint = 'own_case';
  end if;
  if p_decision is null or p_decision not in ('verify', 'reject') then
    raise exception 'decision must be verify or reject' using errcode = '22023';
  end if;

  select * into v_row from public.employer_verifications v where v.user_id = p_user for update;
  if not found or v_row.state <> 'pending'
     or (not private.is_admin(v_me)
         and (private.possibly_minor(p_user) or private.employer_unconfirmed(p_user))) then
    raise exception 'this request isn''t waiting for a decision' using errcode = '42501', hint = 'not_pending';
  end if;

  if p_decision = 'reject' then
    if v_reason is null or char_length(v_reason) > 500 then
      raise exception 'write a reason the employer will see' using errcode = '42501', hint = 'reason_needed';
    end if;
    update public.employer_verifications v
       set state = 'rejected', rejected_by = 'moderator', reject_reason = v_reason, adult_confirmed = false,
           name_changed_from = null, decided_at = now(), decided_by = v_me, documents_deleted_at = null
     where v.user_id = p_user;
    perform private.clear_verification_badge(p_user);
    perform private.notify(p_user, 'verification', 'Verification not approved', v_reason, null::uuid, null::uuid);
  else
    if v_row.kind = 'person' then
      if not coalesce(p_adult_confirmed, false) or v_legal is null or char_length(v_legal) not between 2 and 100 then
        raise exception 'confirm the person is 18 or over and enter their legal name as checked'
          using errcode = '42501', hint = 'reason_needed';
      end if;
      select d.full_name into v_full from public.private_details d where d.user_id = p_user;
      if private.norm_name(v_legal) is distinct from private.norm_name(v_full) then
        raise exception 'the legal name must match the name on the account'
          using errcode = '42501', hint = 'name_mismatch';
      end if;
      if not (private.has_id_document(p_user, 'document') and private.has_id_document(p_user, 'selfie')) then
        raise exception 'the photo of the ID or the selfie is missing' using errcode = '42501', hint = 'documents_missing';
      end if;
    else
      if p_link is null or p_link <> 'business_email' then
        raise exception 'say how you confirmed that this person acts for the company: you wrote to the '
                        'company''s business email and they answered from it'
          using errcode = '42501', hint = 'company_link_needed';
      end if;
      if v_row.business_email is null or private.free_mail_domain(v_row.business_email) then
        raise exception 'the request has no business email on the company''s own domain, so the company can''t '
                        'be verified: ask the person for an address on the company''s domain, or to verify as a '
                        'private person instead'
          using errcode = '42501', hint = 'company_email_not_business';
      end if;
      if v_reg is null or char_length(v_reg) not between 2 and 200 then
        raise exception 'enter the company''s name as the business register (ARES) shows it'
          using errcode = '42501', hint = 'registered_name_needed';
      end if;
    end if;
    update public.employer_verifications v
       set state = 'verified', rejected_by = null, reject_reason = null,
           legal_name = case when v.kind = 'person' then v_legal else v.legal_name end,
           adult_confirmed = (v.kind = 'person'),
           name_changed_from = null, decided_at = now(), decided_by = v_me, documents_deleted_at = null
     where v.user_id = p_user;
    perform set_config('gigvanta.verification_write', 'on', true);
    update public.profiles p
       set verification = v_row.kind,
           verified_company_name = case when v_row.kind = 'company' then v_reg end
     where p.id = p_user;
    perform set_config('gigvanta.verification_write', 'off', true);
    v_badge := case v_row.kind when 'company' then 'Verified company' else 'Verified person' end;
    perform private.notify(p_user, 'verification', 'Verification approved',
                           'Your account now shows the "' || v_badge || '" badge.', null::uuid, null::uuid);
  end if;

  insert into public.moderation_log (moderator_id, action, target_kind, target_id, decision, note, details)
  values (v_me, 'verification', 'verification', p_user, p_decision,
          case when p_decision = 'reject' then v_reason end,
          case when p_decision = 'verify' and v_row.kind = 'company'
               then jsonb_build_object('link', p_link, 'registered_name', v_reg) end);
  return case p_decision when 'verify' then 'verified' else 'rejected' end;
end;
$$;

-- -----------------------------------------------------------------------------
-- 7. Grants
-- -----------------------------------------------------------------------------

revoke all on function private.listing_chars(text) from public, anon, authenticated;
revoke all on function private.listing_text_problem(text, text) from public, anon, authenticated;
revoke all on function private.listing_wage_day(text, date, date, date) from public, anon, authenticated;
revoke all on function private.listing_fixed_min(text, date, date, time, time, date) from public, anon, authenticated;
revoke all on function private.listing_pay_problem(text, numeric, text, date, date, date, numeric, numeric, time, time)
  from public, anon, authenticated;
revoke all on function private.listing_pay_problem(text, numeric, text, date, date, date, numeric, numeric)
  from public, anon, authenticated;
revoke all on function private.listing_problem(public.jobs, public.jobs) from public, anon, authenticated;
revoke all on function private.listing_check(public.jobs, public.jobs) from public, anon, authenticated;
revoke all on function private.listing_strict() from public, anon, authenticated;
revoke all on function private.listing_draft_notice(uuid, uuid, text) from public, anon, authenticated;
revoke all on function private.jobs_text_quality() from public, anon, authenticated;
revoke all on function private.listing_version(public.jobs) from public, anon, authenticated;
revoke all on function private.listing_reheld(uuid, uuid) from public, anon, authenticated;
revoke all on function private.jobs_review_hold() from public, anon, authenticated;
revoke all on function public.mod_listing_queue() from public, anon, authenticated;
revoke all on function public.mod_decide_listing(uuid, text, text, text) from public, anon, authenticated;
grant execute on function public.mod_listing_queue() to authenticated;
grant execute on function public.mod_decide_listing(uuid, text, text, text) to authenticated;
revoke all on function private.support_client_ip() from public, anon, authenticated;
revoke all on function public.submit_support_request(text, text, text, text, text, text) from public;
grant execute on function public.submit_support_request(text, text, text, text, text, text) to anon, authenticated;
revoke all on function private.free_mail_domain(text) from public, anon, authenticated;
revoke all on function public.mod_decide_verification(uuid, text, text, text, boolean, text, text)
  from public, anon, authenticated;
grant execute on function public.mod_decide_verification(uuid, text, text, text, boolean, text, text) to authenticated;

-- The triggers run as the client's role and call these, which run as their
-- owner (signed-out visitors write no jobs).
grant execute on function private.listing_problem(public.jobs, public.jobs) to authenticated;
grant execute on function private.listing_check(public.jobs, public.jobs) to authenticated;
grant execute on function private.listing_strict() to authenticated;
grant execute on function private.listing_draft_notice(uuid, uuid, text) to authenticated;
grant execute on function private.listing_reheld(uuid, uuid) to authenticated;

notify pgrst, 'reload schema';
