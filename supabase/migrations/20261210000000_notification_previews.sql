-- Gigvanta: the text a "New message" or "New comment on your post"
-- notification shows is shortened between whole characters, with "…" when
-- something was cut, as the app does offline (fmt::elide).
--
-- The triggers cut the text with left(body, 120) / left(body, 80): a cut
-- inside an emoji sequence left part of it, which shows as a different emoji
-- (a family cut after "man + joiner + woman" became two separate people),
-- and nothing said the text went on. Earlier migrations are deployed and
-- left untouched; this replaces the two trigger functions.
--
-- private.elide(text, n) keeps the text as it is when it fits in n UTF-16
-- code units (the app's measure). Otherwise it keeps as much as fits in n - 1
-- units, backs off to the start of the character there, and adds "…". A
-- character here is a grapheme as people see it: a letter with its accents,
-- an emoji with its skin tone, variation selector or joined parts, a flag
-- (a pair of regional indicators), a keycap, CR LF. Postgres has no grapheme
-- breaking of its own, so the characters that join are listed below.

-- Code points that attach to the character before them.
create or replace function private.grapheme_extends(p_cp int)
returns boolean
language sql immutable parallel safe
set search_path = pg_catalog, pg_temp
as $$
  select p_cp between x'0300'::int and x'036F'::int      -- combining diacritics
      or p_cp between x'0483'::int and x'0489'::int
      or p_cp between x'0591'::int and x'05BD'::int      -- Hebrew points
      or p_cp in (x'05BF'::int, x'05C1'::int, x'05C2'::int, x'05C4'::int, x'05C5'::int, x'05C7'::int)
      or p_cp between x'0610'::int and x'061A'::int      -- Arabic marks
      or p_cp between x'064B'::int and x'065F'::int
      or p_cp = x'0670'::int
      or p_cp between x'06D6'::int and x'06DC'::int
      or p_cp between x'06DF'::int and x'06E4'::int
      or p_cp between x'0900'::int and x'0903'::int      -- Devanagari signs
      or p_cp between x'093A'::int and x'094F'::int
      or p_cp between x'0951'::int and x'0957'::int
      or p_cp between x'0962'::int and x'0963'::int
      or p_cp between x'0E31'::int and x'0E3A'::int and p_cp <> x'0E32'::int and p_cp <> x'0E33'::int  -- Thai
      or p_cp between x'0E47'::int and x'0E4E'::int
      or p_cp between x'1160'::int and x'11FF'::int      -- Hangul vowel and final jamo
      or p_cp between x'1AB0'::int and x'1AFF'::int
      or p_cp between x'1DC0'::int and x'1DFF'::int
      or p_cp between x'200C'::int and x'200D'::int      -- zero-width (non-)joiner
      or p_cp between x'20D0'::int and x'20FF'::int      -- combining marks for symbols, keycap
      or p_cp between x'FE00'::int and x'FE0F'::int      -- variation selectors
      or p_cp between x'FE20'::int and x'FE2F'::int
      or p_cp between x'1F3FB'::int and x'1F3FF'::int    -- skin tones
      or p_cp between x'E0020'::int and x'E007F'::int    -- tag characters (subdivision flags)
      or p_cp between x'E0100'::int and x'E01EF'::int;
$$;

-- True when the first p_k code points of p_text end inside a character, so
-- the text can't be cut there.
create or replace function private.grapheme_joined(p_text text, p_k int)
returns boolean
language plpgsql immutable parallel safe
set search_path = pg_catalog, pg_temp
as $$
declare
  a int;
  b int;
  j int;
  run int := 0;
begin
  if p_k <= 0 or p_k >= length(p_text) then return false; end if;
  a := ascii(substr(p_text, p_k, 1));
  b := ascii(substr(p_text, p_k + 1, 1));
  if a = 13 and b = 10 then return true; end if;                 -- CR LF
  if a = x'200D'::int then return true; end if;                  -- after a joiner
  if private.grapheme_extends(b) then return true; end if;
  -- Hangul: a leading consonant joins what follows it.
  if a between x'1100'::int and x'115F'::int
     and (b between x'1100'::int and x'11FF'::int or b between x'AC00'::int and x'D7A3'::int) then
    return true;
  end if;
  -- Flags: regional indicators pair up, counted from the start of the run.
  if a between x'1F1E6'::int and x'1F1FF'::int and b between x'1F1E6'::int and x'1F1FF'::int then
    j := p_k;
    while j >= 1 and ascii(substr(p_text, j, 1)) between x'1F1E6'::int and x'1F1FF'::int loop
      run := run + 1;
      j := j - 1;
    end loop;
    return run % 2 = 1;
  end if;
  return false;
end;
$$;

create or replace function private.elide(p_text text, p_max int)
returns text
language plpgsql immutable parallel safe
set search_path = pg_catalog, pg_temp
as $$
declare
  n int := length(p_text);
  i int := 0;
  k int := 0;
  units int := 0;
  w int;
  lim int;
begin
  if p_text is null or p_max is null then return p_text; end if;
  -- Fits (in UTF-16 units)?
  while i < n loop
    i := i + 1;
    units := units + case when ascii(substr(p_text, i, 1)) > 65535 then 2 else 1 end;
    exit when units > p_max;
  end loop;
  if units <= p_max then return p_text; end if;
  -- Room for the "…", then back to the start of the character there.
  lim := greatest(0, p_max - 1);
  units := 0;
  while k < n loop
    w := case when ascii(substr(p_text, k + 1, 1)) > 65535 then 2 else 1 end;
    exit when units + w > lim;
    units := units + w;
    k := k + 1;
  end loop;
  while k > 0 and private.grapheme_joined(p_text, k) loop
    k := k - 1;
  end loop;
  return left(p_text, k) || '…';
end;
$$;

revoke all on function private.grapheme_extends(int) from public, anon, authenticated;
revoke all on function private.grapheme_joined(text, int) from public, anon, authenticated;
revoke all on function private.elide(text, int) from public, anon, authenticated;

-- New message: bump conversations.last_message_at and notify the other side
-- (as in 20261202000000_microwork.sql; the preview is now cut as above, from
-- the trimmed text, as MessagingService::sendMessage does).
create or replace function private.messages_after_insert()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_conv   public.conversations%rowtype;
  v_other  uuid;
  v_sender text;
begin
  update public.conversations
     set last_message_at = greatest(coalesce(last_message_at, new.created_at), new.created_at)
   where id = new.conversation_id
  returning * into v_conv;
  v_other := case when v_conv.user_a = new.sender_id then v_conv.user_b else v_conv.user_a end;
  select display_name into v_sender from public.profiles where id = new.sender_id;
  perform private.notify(v_other, 'message', format('New message from %s', v_sender),
                         private.elide(regexp_replace(new.body, '^\s+|\s+$', '', 'g'), 120),
                         new.conversation_id);
  return null;
end;
$$;

-- A comment tells the post's author (as in
-- 20261205000000_comment_notifications.sql; the comment's text is now cut as
-- above, as PostsService::addComment does).
create or replace function private.post_comments_after_insert()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_author    uuid;
  v_commenter text;
begin
  select author_id into v_author from public.posts where id = new.post_id and not deleted;
  if v_author is null or v_author = new.author_id or new.deleted
     or public.is_blocked(v_author, new.author_id) then
    return null;
  end if;
  select display_name into v_commenter from public.profiles where id = new.author_id;
  perform private.notify(v_author, 'comment', 'New comment on your post',
                         format('%s: %s', v_commenter, private.elide(new.body, 80)), new.post_id);
  return null;
end;
$$;

revoke all on function private.messages_after_insert() from public, anon, authenticated;
revoke all on function private.post_comments_after_insert() from public, anon, authenticated;

notify pgrst, 'reload schema';
