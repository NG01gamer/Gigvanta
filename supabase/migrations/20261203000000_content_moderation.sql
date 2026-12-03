-- =============================================================================
-- MicroWork: content moderation and private profiles on the public website
--
--   1. Posts and comments reported by 3+ distinct users (not counting the
--      author) are hidden on the server, the same way jobs already are. The
--      `hidden` flag is moderation-only: clients cannot set or clear it.
--      Hidden content is gone for the website (anon) and for every signed-in
--      user except its author, whose app receives the flag and hides it too.
--   2. Youth platform rule: a profile with private_profile = true is not
--      readable by anon (the public website), and neither is anything that
--      person wrote: posts, comments, job ads and reviews (written by them or
--      about them). Signed-in users still see them as before (masked name).
--
-- Idempotent: safe to run again.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Moderation flag on posts and comments
-- -----------------------------------------------------------------------------

alter table public.posts         add column if not exists hidden boolean not null default false;
alter table public.post_comments add column if not exists hidden boolean not null default false;

-- Posts/comments: author (and post) fixed; deleting scrubs the text and is
-- final (a deleted row stays deleted, so its text never comes back).
-- `hidden` is moderation-only (set by private.reports_auto_hide).
create or replace function private.feed_guard()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if current_user in ('anon', 'authenticated') then
    if tg_op = 'INSERT' then
      if new.deleted then raise exception 'cannot insert a deleted row' using errcode = '42501'; end if;
      new.hidden := false;
      return new;
    end if;
    if new.author_id is distinct from old.author_id then
      raise exception 'author_id cannot change' using errcode = '42501';
    end if;
    -- (posts has no post_id; compare via jsonb so the same function fits both)
    if (to_jsonb(new) ->> 'post_id') is distinct from (to_jsonb(old) ->> 'post_id') then
      raise exception 'post_id cannot change' using errcode = '42501';
    end if;
    new.hidden := old.hidden;  -- silently keep the moderation flag
    if old.deleted then
      new.deleted := true;
      new.body := old.body;
    end if;
  end if;
  if new.deleted and (tg_op = 'INSERT' or not old.deleted) then
    new.body := '[deleted]';
  end if;
  return new;
end;
$$;

-- 3 distinct reporters (other than the author / employer) hide a job, post or
-- comment. Replaces private.reports_hide_job, which handled jobs only.
create or replace function private.reports_auto_hide()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_owner uuid; v_count int;
begin
  if new.target_kind = 'job' then
    select employer_id into v_owner from public.jobs where id = new.target_id;
  elsif new.target_kind = 'post' then
    select author_id into v_owner from public.posts where id = new.target_id;
  elsif new.target_kind = 'comment' then
    select author_id into v_owner from public.post_comments where id = new.target_id;
  else
    return null;
  end if;
  if v_owner is null then return null; end if;

  select count(distinct reporter_id) into v_count
    from public.reports
   where target_kind = new.target_kind and target_id = new.target_id and reporter_id <> v_owner;
  if v_count < 3 then return null; end if;

  if new.target_kind = 'job' then
    update public.jobs set hidden = true where id = new.target_id and not hidden;
  elsif new.target_kind = 'post' then
    update public.posts set hidden = true where id = new.target_id and not hidden;
  else
    update public.post_comments set hidden = true where id = new.target_id and not hidden;
  end if;
  return null;
end;
$$;

drop trigger if exists reports_hide_job on public.reports;
drop trigger if exists reports_auto_hide on public.reports;
create trigger reports_auto_hide after insert on public.reports
  for each row execute function private.reports_auto_hide();
drop function if exists private.reports_hide_job();
revoke all on function private.reports_auto_hide() from public, anon, authenticated;

-- Catch up on content that already crossed the threshold before this migration.
update public.posts po set hidden = true
 where not po.hidden
   and (select count(distinct r.reporter_id) from public.reports r
         where r.target_kind = 'post' and r.target_id = po.id and r.reporter_id <> po.author_id) >= 3;
update public.post_comments c set hidden = true
 where not c.hidden
   and (select count(distinct r.reporter_id) from public.reports r
         where r.target_kind = 'comment' and r.target_id = c.id and r.reporter_id <> c.author_id) >= 3;

-- Nobody can like or comment on a hidden post.
create or replace function private.post_visible(p_post uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select exists (select 1 from public.posts p
                  where p.id = p_post and not p.deleted and not p.hidden
                    and (p.author_id = auth.uid() or not public.is_blocked(auth.uid(), p.author_id)));
$$;

-- -----------------------------------------------------------------------------
-- 2. Row level security
-- -----------------------------------------------------------------------------
-- anon policies check the author's profile with a plain subquery on profiles;
-- RLS applies inside it, so a private profile simply isn't found.

-- profiles: anon (website) sees public profiles only; signed-in users see all
-- (display_name is already masked for private profiles).
drop policy if exists profiles_select_all  on public.profiles;
drop policy if exists profiles_select_anon on public.profiles;
drop policy if exists profiles_select_auth on public.profiles;
create policy profiles_select_anon on public.profiles
  for select to anon using (not private_profile);
create policy profiles_select_auth on public.profiles
  for select to authenticated using (true);

-- jobs (anon): open, not hidden, and posted by a public profile.
drop policy if exists jobs_select_anon on public.jobs;
create policy jobs_select_anon on public.jobs
  for select to anon
  using (status = 'open' and not hidden
         and exists (select 1 from public.profiles pr where pr.id = employer_id and not pr.private_profile));

-- reviews: anon only sees reviews between two public profiles.
drop policy if exists reviews_select_all  on public.reviews;
drop policy if exists reviews_select_anon on public.reviews;
drop policy if exists reviews_select_auth on public.reviews;
create policy reviews_select_anon on public.reviews
  for select to anon
  using (exists (select 1 from public.profiles pr where pr.id = reviewer_id and not pr.private_profile)
         and exists (select 1 from public.profiles pr where pr.id = target_id and not pr.private_profile));
create policy reviews_select_auth on public.reviews
  for select to authenticated using (true);

-- posts: anon sees non-deleted, non-hidden posts of public profiles. Signed-in
-- users see their own posts always (including soft-deleted and hidden ones, so
-- both sync) and other people's unless hidden or blocked either way.
drop policy if exists posts_select_anon on public.posts;
create policy posts_select_anon on public.posts
  for select to anon
  using (not deleted and not hidden
         and exists (select 1 from public.profiles pr where pr.id = author_id and not pr.private_profile));
drop policy if exists posts_select_auth on public.posts;
create policy posts_select_auth on public.posts
  for select to authenticated
  using (author_id = (select auth.uid())
         or (not hidden and not public.is_blocked((select auth.uid()), author_id)));

-- post_comments: same rules; anon also needs the post itself to be visible.
drop policy if exists post_comments_select_anon on public.post_comments;
create policy post_comments_select_anon on public.post_comments
  for select to anon
  using (not deleted and not hidden
         and exists (select 1 from public.profiles pr where pr.id = author_id and not pr.private_profile)
         and exists (select 1 from public.posts p where p.id = post_id and not p.deleted and not p.hidden));
drop policy if exists post_comments_select_auth on public.post_comments;
create policy post_comments_select_auth on public.post_comments
  for select to authenticated
  using (author_id = (select auth.uid())
         or (not hidden and not public.is_blocked((select auth.uid()), author_id)));

-- -----------------------------------------------------------------------------
-- 3. Website views
-- -----------------------------------------------------------------------------
-- public_jobs joins profiles, so a private employer's jobs drop out for anon.
-- public_feed also hides moderated content for signed-in callers (who may see
-- their own hidden post through the table, but not in the public feed).

create or replace view public.public_feed with (security_invoker = on) as
select po.id,
       po.author_id,
       pr.display_name  as author_name,
       pr.avatar_color  as author_avatar_color,
       po.body,
       po.created_at,
       po.updated_at,
       (select count(*)::int from public.post_likes l    where l.post_id = po.id and not l.deleted) as like_count,
       (select count(*)::int from public.post_comments c
         where c.post_id = po.id and not c.deleted and not c.hidden)                                as comment_count
  from public.posts po
  join public.profiles pr on pr.id = po.author_id
 where not po.deleted and not po.hidden;

-- -----------------------------------------------------------------------------
-- 4. Grants
-- -----------------------------------------------------------------------------

grant select (hidden) on public.posts, public.post_comments to anon;
grant select on public.public_feed to anon, authenticated;

notify pgrst, 'reload schema';
