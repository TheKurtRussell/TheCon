-- =====================================================================
-- The CON: Phase 9 (security tidy-up)
-- Run once in Supabase: SQL Editor > New query > paste all > Run.
-- Needs Phases 2-8 first. Safe to re-run.
--
--   * 18+ is now enforced by the database, not just the sign-up form.
--   * is_blocked_pair() only answers about yourself, so nobody can ask
--     "did these two strangers block each other?" or "is X suspended?".
--   * Photo files are hidden from blocked people too (not just the
--     photo list), matching "block hides people both ways everywhere".
--   * Two small helper functions get a fixed search_path.
--   * Removes table permissions the app never uses (TRUNCATE etc.).
-- =====================================================================

-- ---------- 18+ check in the database ----------
-- Runs every time a birthdate is saved. Under 18 (or a silly date) is refused.
create or replace function public.check_adult_birthdate()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  if new.birthdate < date '1900-01-01' then
    raise exception 'Please enter a real birthdate.';
  end if;
  if new.birthdate > (current_date - interval '18 years')::date then
    raise exception 'The CON is for adults 18 and over.';
  end if;
  return new;
end;
$$;

drop trigger if exists adult_birthdate on public.profile_private;
create trigger adult_birthdate
  before insert or update of birthdate on public.profile_private
  for each row execute function public.check_adult_birthdate();

-- ---------- Block check only answers about yourself ----------
-- Every policy and function already passes the signed-in person as a or b.
-- Asking about two other people now just returns true ("treat as blocked"),
-- which hides things rather than revealing anything.
create or replace function public.is_blocked_pair(a uuid, b uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select case
    when auth.uid() is null or auth.uid() not in (a, b) then true
    else exists (
      select 1 from public.blocks
      where (blocker_id = a and blocked_id = b) or (blocker_id = b and blocked_id = a)
    ) or exists (
      select 1 from public.suspensions where user_id = a or user_id = b
    )
  end;
$$;
revoke all on function public.is_blocked_pair(uuid, uuid) from public, anon;
grant execute on function public.is_blocked_pair(uuid, uuid) to authenticated;

-- ---------- Photo files respect blocks ----------
-- Each person's photos live in a folder named after their user id.
drop policy if exists "members can view photo files" on storage.objects;
create policy "members can view photo files" on storage.objects
  for select to authenticated
  using (
    bucket_id = 'photos'
    and case
      when (storage.foldername(name))[1] ~ '^[0-9a-f-]{36}$'
        then not public.is_blocked_pair(auth.uid(), ((storage.foldername(name))[1])::uuid)
      else false
    end
  );

-- ---------- Fixed search_path on two helpers ----------
alter function public.seeded_order(text, integer) set search_path = public;
alter function public.duel_time_limit() set search_path = public;

-- ---------- Remove unused table permissions ----------
-- The app never needs these; removing them is belt-and-braces.
revoke truncate, trigger, references on all tables in schema public from anon, authenticated;
