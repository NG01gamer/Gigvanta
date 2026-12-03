-- Jobs use the same fixed categories and districts as the desktop app, so the
-- app's filters always match. NOT VALID: checked for new and edited rows only.
alter table public.jobs drop constraint if exists jobs_category_canonical;
alter table public.jobs add constraint jobs_category_canonical check (category in (
  'Tutoring', 'Programming', 'Graphic design', 'Pet sitting', 'Gardening', 'Photography',
  'Event assistance', 'Retail assistance', 'Social media', 'Freelancing', 'Household assistance'
)) not valid;

alter table public.jobs drop constraint if exists jobs_location_canonical;
alter table public.jobs add constraint jobs_location_canonical
  check (location ~ '^Praha ([1-9]|10)$') not valid;
