-- Applications are rate limited, like messages, posts and reports already are.
-- Sign-up in the browser makes it easy to apply to every open job at once, so
-- an account may now send:
--
--   * 30 applications in any 24 hours while it is new, and
--   * 100 in any 24 hours once it is established.
--
-- "Established" is the same for every rate-limit kind (private.rate_limit):
-- the account's profile was created at least 24 hours ago. The profile is
-- made by the server at sign-up and its created_at never changes afterwards.
--
-- What counts: each new application a signed-in person sends. Not counted:
-- a copy the server already has (sent again after a lost answer, under the
-- same id), a refused application (a duplicate, a closed job, a minimum age),
-- applying again after withdrawing (that reopens the same row), and rows the
-- server's own roles write.
--
-- Over the limit, the insert is refused with HTTP 429 (code PT429, hint
-- rate_limit, details application) and nothing is saved or sent to the
-- employer. The 1.1 app keeps such an application in its queue and sends it
-- when the limit allows; the 1.0 app removes it and says it couldn't be sent.
--
-- Additive only: one new row in private.rate_limits and one new trigger,
-- using the existing private.rate_limit_insert(). Moderators' existing
-- moderation_reset_rate_limits(user) clears this count too.

insert into private.rate_limits (kind, per, new_account, established) values
  ('application', interval '1 day', 30, 100)
on conflict (kind, per) do nothing;

-- Named like the other rate-limit triggers. The count is part of the insert,
-- so when anything else refuses the application (a guard trigger, the
-- insert policy, the one-per-job rule), the count goes with it.
drop trigger if exists rate_limit on public.applications;
create trigger rate_limit before insert on public.applications
  for each row execute function private.rate_limit_insert('application');

notify pgrst, 'reload schema';
