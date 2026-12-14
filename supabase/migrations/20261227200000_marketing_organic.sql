-- Marketing: sign-ups from organic posts (ads without a campaign) are counted.
--
-- The generator gives every ad without a campaign the link name
-- organic-YYYY-MM (marketing/src/concepts.mjs organicCampaign: the month the
-- ad was made). Until now the sign-up trigger only counted a link name that
-- is a campaign's, so every sign-up from such a post was dropped.
--
--   * private.marketing_attribution() (20261226000000_marketing.sql) also
--     counts organic-YYYY-MM when the month is this one or the last one in
--     Prague: a bounded set (two names at any time), so sign-up details can't
--     fill marketing_signups with made-up names. Everything else is as before:
--     the source and role are normalised the same way, utm_campaign and
--     utm_source come out of the details on the insert and on every later
--     update, and attribution never stops a sign-up. Still a count per Prague
--     day, link name, source and role; never a person.
--   * Link names starting with organic- are kept for these posts: a campaign
--     can't take one (trigger marketing_campaigns_organic, 400 campaign_utm),
--     so an organic count is never mixed into a campaign's numbers.
--   * The admins' dashboard: rpc/marketing_analytics marks each sign-up row
--     of an organic post (`organic` true, `month` 'YYYY-MM', no campaign);
--     rpc/marketing_list_campaigns counts a campaign's sign-ups without them.
--
-- Additive: three new private functions (one a trigger's) and one trigger on
-- public.marketing_campaigns; three functions redefined from their newest
-- bodies (all in 20261226000000_marketing.sql) with the same signatures and
-- grants. No table changes, nothing in the auth schema. Safe to run twice.

-- -----------------------------------------------------------------------------
-- 1. Which link names are organic
-- -----------------------------------------------------------------------------

-- True for the shape of an organic post's link name: organic-YYYY-MM.
create or replace function private.marketing_is_organic(p text)
returns boolean
language sql immutable
set search_path = ''
as $$
  select coalesce(p ~ '^organic-[0-9]{4}-(0[1-9]|1[0-2])$', false);
$$;

-- True for organic-YYYY-MM of this month or the last one in Prague: the only
-- organic link names a sign-up is counted under.
create or replace function private.marketing_organic_now(p text)
returns boolean
language sql stable
set search_path = ''
as $$
  select private.marketing_is_organic(p)
     and substr(p, 9) in (to_char(date_trunc('month', now() at time zone 'Europe/Prague'), 'YYYY-MM'),
                          to_char(date_trunc('month', now() at time zone 'Europe/Prague') - interval '1 month',
                                  'YYYY-MM'));
$$;

-- -----------------------------------------------------------------------------
-- 2. Sign-ups from a campaign's link or an organic post's
-- -----------------------------------------------------------------------------

-- As in 20261226000000_marketing.sql, and a link name of an organic post of
-- this month or the last one (private.marketing_organic_now) counts too.
create or replace function private.marketing_attribution()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_meta     jsonb;
  v_campaign text;
  v_source   text;
  v_role     text;
begin
  if tg_op = 'INSERT' then
    begin
      v_meta := new.raw_user_meta_data;
      if jsonb_typeof(v_meta) = 'object' and jsonb_typeof(v_meta -> 'utm_campaign') = 'string' then
        v_campaign := v_meta ->> 'utm_campaign';
        if v_campaign ~ '^[a-z0-9-]{3,40}$'
           and (exists (select 1 from public.marketing_campaigns c where c.utm_campaign = v_campaign)
                or private.marketing_organic_now(v_campaign)) then
          v_source := case when jsonb_typeof(v_meta -> 'utm_source') = 'string'
                            and (v_meta ->> 'utm_source') ~ '^[a-z0-9-]{1,20}$'
                           then v_meta ->> 'utm_source' else 'unknown' end;
          -- An organic name is public and always valid, so its source is
          -- held to the platforms the generator posts to: no junk rows.
          if not exists (select 1 from public.marketing_campaigns c where c.utm_campaign = v_campaign)
             and v_source not in ('tiktok', 'instagram', 'youtube', 'facebook') then
            v_source := 'unknown';
          end if;
          v_role := lower(btrim(coalesce(case when jsonb_typeof(v_meta -> 'role') = 'string'
                                              then v_meta ->> 'role' end, '')));
          if v_role not in ('worker', 'employer') then
            v_role := 'unknown';
          end if;
          insert into public.marketing_signups as s (day, utm_campaign, utm_source, role, count)
          values ((now() at time zone 'Europe/Prague')::date, v_campaign, v_source, v_role, 1)
          on conflict (day, utm_campaign, utm_source, role) do update set count = s.count + 1;
        end if;
      end if;
    exception when others then
      null;  -- attribution never stops a sign-up
    end;
  end if;
  if jsonb_typeof(new.raw_user_meta_data) = 'object'
     and (new.raw_user_meta_data ? 'utm_campaign' or new.raw_user_meta_data ? 'utm_source') then
    new.raw_user_meta_data := new.raw_user_meta_data - 'utm_campaign' - 'utm_source';
  end if;
  return new;
end;
$$;

-- The trigger marketing_attribution on auth.users (20261226000000_marketing.sql)
-- runs this function and stays as it is: nothing here touches the auth schema.

-- -----------------------------------------------------------------------------
-- 3. organic- names are the organic posts'
-- -----------------------------------------------------------------------------

-- A new campaign, or a campaign whose link name changes, can't take a name
-- starting with organic- (400 campaign_utm). A campaign that already had one
-- keeps it, and its other fields still change.
create or replace function private.marketing_campaigns_organic()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if new.utm_campaign like 'organic-%'
     and (tg_op = 'INSERT' or new.utm_campaign is distinct from old.utm_campaign) then
    raise exception 'link names starting with organic- are kept for posts without a campaign'
      using errcode = '22023', hint = 'campaign_utm';
  end if;
  return new;
end;
$$;

create or replace trigger marketing_campaigns_organic
  before insert or update of utm_campaign on public.marketing_campaigns
  for each row execute function private.marketing_campaigns_organic();

-- -----------------------------------------------------------------------------
-- 4. The admins' dashboard
-- -----------------------------------------------------------------------------

-- Campaigns, newest first, each with `ads` (how many) and `signups` (all
-- counted so far under its link name; never an organic post's).
create or replace function public.marketing_list_campaigns()
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
begin
  perform private.admin_caller();
  return coalesce((
    select jsonb_agg(to_jsonb(c) || jsonb_build_object(
             'ads', (select count(*) from public.marketing_ads a where a.campaign_id = c.id),
             'signups', coalesce((select sum(s.count) from public.marketing_signups s
                                   where s.utm_campaign = c.utm_campaign
                                     and not private.marketing_is_organic(s.utm_campaign)), 0))
           order by c.created_at desc, c.id)
      from public.marketing_campaigns c), '[]'::jsonb);
end;
$$;

-- The last p_days days (1..365, default 30): {days, since,
--   ads: each ad with numbers captured in that time, its latest numbers
--        (views, likes, comments, shares, clicks, captured_at),
--   signups: per link name, Prague day, source and role; each with
--            `organic` (true for an organic post's organic-YYYY-MM, which
--            then has `month` 'YYYY-MM' and no campaign) or the campaign's
--            id and name,
--   variants: per template and variant, the sum of the ads' latest numbers}.
create or replace function public.marketing_analytics(p_days int default 30)
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_days  int := least(greatest(coalesce(p_days, 30), 1), 365);
  v_since date := (now() at time zone 'Europe/Prague')::date - (v_days - 1);
  v_from  timestamptz := v_since::timestamp at time zone 'Europe/Prague';
begin
  perform private.admin_caller();
  return jsonb_build_object(
    'days', v_days,
    'since', v_since,
    'ads', coalesce((
      select jsonb_agg(jsonb_build_object(
               'ad_id', a.id, 'template', a.template, 'variant', a.variant, 'lang', a.lang, 'format', a.format,
               'status', a.status, 'platform', coalesce(m.platform, a.platform), 'campaign_id', a.campaign_id,
               'campaign_name', c.name, 'published_at', a.published_at, 'post_url', a.post_url,
               'captured_at', m.captured_at, 'views', m.views, 'likes', m.likes, 'comments', m.comments,
               'shares', m.shares, 'clicks', m.clicks)
             order by m.views desc nulls last, a.created_at desc)
        from public.marketing_ads a
        join lateral (select * from public.marketing_metrics mm where mm.ad_id = a.id
                       order by mm.captured_at desc, mm.id desc limit 1) m on true
        left join public.marketing_campaigns c on c.id = a.campaign_id
       where m.captured_at >= v_from), '[]'::jsonb),
    'signups', coalesce((
      select jsonb_agg(jsonb_build_object('day', s.day, 'utm_campaign', s.utm_campaign, 'campaign_id', c.id,
                                          'campaign_name', c.name, 'utm_source', s.utm_source, 'role', s.role,
                                          'count', s.count, 'organic', o.organic,
                                          'month', case when o.organic then substr(s.utm_campaign, 9) end)
                       order by s.day desc, s.utm_campaign, s.utm_source, s.role)
        from public.marketing_signups s
        cross join lateral (select private.marketing_is_organic(s.utm_campaign) as organic) o
        left join public.marketing_campaigns c on c.utm_campaign = s.utm_campaign and not o.organic
       where s.day >= v_since), '[]'::jsonb),
    'variants', coalesce((
      select jsonb_agg(jsonb_build_object('template', v.template, 'variant', v.variant, 'ads', v.ads,
                                          'views', v.views, 'likes', v.likes, 'comments', v.comments,
                                          'shares', v.shares, 'clicks', v.clicks)
                       order by v.template, v.variant)
        from (select a.template, a.variant, count(*) as ads, coalesce(sum(m.views), 0) as views,
                     coalesce(sum(m.likes), 0) as likes, coalesce(sum(m.comments), 0) as comments,
                     coalesce(sum(m.shares), 0) as shares, sum(m.clicks) as clicks
                from public.marketing_ads a
                join lateral (select * from public.marketing_metrics mm where mm.ad_id = a.id
                               order by mm.captured_at desc, mm.id desc limit 1) m on true
               where m.captured_at >= v_from
               group by a.template, a.variant) v), '[]'::jsonb));
end;
$$;

-- -----------------------------------------------------------------------------
-- 5. Grants, written out
-- -----------------------------------------------------------------------------

revoke all on function private.marketing_is_organic(text), private.marketing_organic_now(text),
  private.marketing_attribution(), private.marketing_campaigns_organic()
  from public, anon, authenticated;

revoke all on function public.marketing_list_campaigns(), public.marketing_analytics(int)
  from public, anon, authenticated;
grant execute on function public.marketing_list_campaigns(), public.marketing_analytics(int) to authenticated;

notify pgrst, 'reload schema';
