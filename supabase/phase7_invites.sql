-- =====================================================================
-- The CON: Phase 7 (invite-only beta)
-- Run once in Supabase: SQL Editor > New query > paste all > Run.
-- Needs Phases 2-6 first. Safe to re-run.
--
-- While invite-only is ON, every new sign-up needs a valid invite code.
-- This is checked inside the database, so it can't be skipped by going
-- around the website. Turn it off later from the Moderation page.
-- Note: while it's ON, users added by hand in the Supabase dashboard need
-- an invite too, so switch it off first if you ever add someone that way.
-- =====================================================================

-- ---------- Site settings (one row) ----------
create table if not exists public.app_settings (
  id boolean primary key default true check (id),
  invite_only boolean not null default true
);
insert into public.app_settings (id) values (true) on conflict (id) do nothing;
alter table public.app_settings enable row level security; -- no policies: hidden

-- ---------- Invite codes ----------
create table if not exists public.invite_codes (
  code text primary key check (code ~ '^[A-Z0-9-]{4,32}$'),
  note text check (char_length(note) <= 200),
  max_uses int not null default 1 check (max_uses between 1 and 10000),
  uses int not null default 0,
  active boolean not null default true,
  expires_at timestamptz,
  created_by uuid references auth.users (id) on delete set null,
  created_at timestamptz not null default now()
);
alter table public.invite_codes enable row level security; -- no policies: hidden

create table if not exists public.invite_redemptions (
  user_id uuid primary key references auth.users (id) on delete cascade,
  code text not null references public.invite_codes (code) on delete cascade,
  redeemed_at timestamptz not null default now()
);
alter table public.invite_redemptions enable row level security; -- no policies: hidden

-- ---------- Public checks used by the sign-up page ----------
create or replace function public.signup_needs_invite()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select coalesce((select invite_only from public.app_settings where id), false);
$$;

create or replace function public.invite_code_ok(try_code text)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select not public.signup_needs_invite() or exists (
    select 1 from public.invite_codes c
    where c.code = upper(btrim(coalesce(try_code, '')))
      and c.active and c.uses < c.max_uses
      and (c.expires_at is null or c.expires_at > now())
  );
$$;

-- ---------- The gate itself: runs on every new account ----------
create or replace function public.redeem_invite_on_signup()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  c text := upper(btrim(coalesce(new.raw_user_meta_data ->> 'invite_code', '')));
begin
  if not public.signup_needs_invite() then
    return new;
  end if;

  update public.invite_codes
  set uses = uses + 1
  where code = c and active and uses < max_uses
    and (expires_at is null or expires_at > now());
  if not found then
    raise exception 'A valid invite code is required to join The CON';
  end if;

  insert into public.invite_redemptions (user_id, code) values (new.id, c);
  return new;
end;
$$;

drop trigger if exists invite_gate on auth.users;
create trigger invite_gate
  after insert on auth.users
  for each row execute function public.redeem_invite_on_signup();

-- ---------- Moderator tools ----------
create or replace function public.admin_invites()
returns table (
  code text, note text, max_uses int, uses int, active boolean,
  expires_at timestamptz, created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = public
as $$
#variable_conflict use_column
begin
  if not public.is_admin() then
    raise exception 'Moderators only';
  end if;
  return query
  select c.code, c.note, c.max_uses, c.uses, c.active, c.expires_at, c.created_at
  from public.invite_codes c
  order by c.active desc, c.created_at desc
  limit 200;
end;
$$;

-- Makes a code like CON-7KQ2PX (no look-alike characters such as 0/O or 1/I).
create or replace function public.admin_create_invite(note text, max_uses int, days_valid int)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  alphabet constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  new_code text;
  i int;
begin
  if not public.is_admin() then
    raise exception 'Moderators only';
  end if;
  loop
    new_code := 'CON-';
    for i in 1..6 loop
      new_code := new_code || substr(alphabet, 1 + floor(random() * length(alphabet))::int, 1);
    end loop;
    exit when not exists (select 1 from public.invite_codes c where c.code = new_code);
  end loop;

  insert into public.invite_codes (code, note, max_uses, expires_at, created_by)
  values (
    new_code,
    nullif(left(btrim(coalesce(note, '')), 200), ''),
    greatest(1, least(coalesce(max_uses, 1), 10000)),
    case when coalesce(days_valid, 0) > 0 then now() + make_interval(days => days_valid) end,
    auth.uid()
  );
  return new_code;
end;
$$;

create or replace function public.admin_set_invite_active(target text, on_off boolean)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_admin() then
    raise exception 'Moderators only';
  end if;
  update public.invite_codes set active = on_off where code = target;
end;
$$;

create or replace function public.admin_set_invite_only(on_off boolean)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_admin() then
    raise exception 'Moderators only';
  end if;
  update public.app_settings set invite_only = on_off where id;
end;
$$;

-- ---------- Access ----------
revoke all on function public.signup_needs_invite() from public;
revoke all on function public.invite_code_ok(text) from public;
revoke all on function public.redeem_invite_on_signup() from public;
revoke all on function public.admin_invites() from public;
revoke all on function public.admin_create_invite(text, int, int) from public;
revoke all on function public.admin_set_invite_active(text, boolean) from public;
revoke all on function public.admin_set_invite_only(boolean) from public;
grant execute on function public.signup_needs_invite() to anon, authenticated;
grant execute on function public.invite_code_ok(text) to anon, authenticated;
grant execute on function public.admin_invites() to authenticated;
grant execute on function public.admin_create_invite(text, int, int) to authenticated;
grant execute on function public.admin_set_invite_active(text, boolean) to authenticated;
grant execute on function public.admin_set_invite_only(boolean) to authenticated;
