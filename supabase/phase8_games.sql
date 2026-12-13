-- =====================================================================
-- The CON: Phase 8 (more games + harder-to-game trivia)
-- Run once in Supabase: SQL Editor > New query > paste all > Run.
-- Needs Phases 2-7 first. Safe to re-run.
--
--   * Trivia Duel: 20-second timer (checked by the database), answers
--     shuffled differently for every player and game, questions neither
--     player has seen are picked first, and a bigger question bank.
--   * Well, Technically…: spot the one wrong detail in a geeky statement.
--   * Two Truths & a Lie: write three facts about yourself; matches guess.
--   * This or That: quick preference picks; matches see how much you agree.
-- =====================================================================

-- ---------- Question kinds ----------
alter table public.trivia_questions
  add column if not exists kind text not null default 'trivia',
  add column if not exists explanation text;
alter table public.trivia_questions drop constraint if exists trivia_questions_kind_check;
alter table public.trivia_questions add constraint trivia_questions_kind_check check (kind in ('trivia', 'technically'));

alter table public.duels add column if not exists kind text not null default 'trivia';
alter table public.duels drop constraint if exists duels_kind_check;
alter table public.duels add constraint duels_kind_check check (kind in ('trivia', 'technically'));

-- Time-outs are stored with no choice.
alter table public.duel_answers alter column choice drop not null;
alter table public.duel_answers add column if not exists timed_out boolean not null default false;

-- When each player first saw each question (for the 20-second timer).
create table if not exists public.duel_question_starts (
  duel_id uuid not null references public.duels (id) on delete cascade,
  player_id uuid not null references public.profiles (id) on delete cascade,
  idx smallint not null,
  started_at timestamptz not null default now(),
  primary key (duel_id, player_id, idx)
);
alter table public.duel_question_starts enable row level security; -- no policies: hidden

-- ---------- Helpers ----------
-- A shuffle of 0..n-1 that's the same every time for the same seed, so a
-- player always sees their own order, but every player and game differs.
create or replace function public.seeded_order(seed text, n int)
returns int[]
language sql
immutable
as $$
  select array(select i from generate_series(0, n - 1) as i order by md5(seed || ':' || i));
$$;

create or replace function public.duel_time_limit()
returns int
language sql
immutable
as $$ select 20 $$;

-- ---------- Start a duel (trivia or technically) ----------
drop function if exists public.start_duel(uuid);
create or replace function public.start_duel(other uuid, game text default 'trivia')
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  me uuid := auth.uid();
  existing uuid;
  seen int[];
  picked int[];
  new_id uuid;
begin
  if me is null or other is null or not public.is_match(other) then
    raise exception 'You can only play with your matches';
  end if;
  if game not in ('trivia', 'technically') then
    raise exception 'Unknown game';
  end if;

  select d.id into existing from public.duels d
  where d.status = 'active' and d.kind = game
    and ((d.player_a = me and d.player_b = other) or (d.player_a = other and d.player_b = me))
  order by d.created_at desc limit 1;
  if existing is not null then
    return existing;
  end if;

  -- Every question either player has already been asked, in any duel.
  seen := array(
    select distinct q from public.duels d, unnest(d.question_ids) as q
    where d.player_a in (me, other) or d.player_b in (me, other)
  );

  -- Fandoms you share first, unseen questions first...
  picked := array(
    select t.id from public.trivia_questions t
    where t.kind = game and t.fandom_id in (
      select a.fandom_id from public.profile_fandoms a
      join public.profile_fandoms b on b.fandom_id = a.fandom_id and b.profile_id = other
      where a.profile_id = me
    )
    order by (t.id = any (seen)), random()
    limit 3
  );
  -- ...then anything else of this kind, still unseen first.
  picked := picked || array(
    select t.id from public.trivia_questions t
    where t.kind = game and not (t.id = any (picked))
    order by (t.id = any (seen)), (t.fandom_id is null) desc, random()
    limit 5 - coalesce(array_length(picked, 1), 0)
  );
  if coalesce(array_length(picked, 1), 0) < 5 then
    raise exception 'Not enough questions for this game yet';
  end if;

  insert into public.duels (player_a, player_b, question_ids, kind)
  values (me, other, picked, game)
  returning id into new_id;
  return new_id;
end;
$$;

-- ---------- Start the clock on my next question ----------
create or replace function public.open_question(did uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  me uuid := auth.uid();
  d public.duels%rowtype;
  n int;
  started timestamptz;
begin
  select * into d from public.duels where id = did;
  if not found or me is null or me not in (d.player_a, d.player_b) or d.status <> 'active' then
    return null;
  end if;
  select count(*) into n from public.duel_answers a where a.duel_id = did and a.player_id = me;
  if n >= array_length(d.question_ids, 1) then
    return null;
  end if;

  insert into public.duel_question_starts (duel_id, player_id, idx)
  values (did, me, n)
  on conflict (duel_id, player_id, idx) do nothing;
  select s.started_at into started from public.duel_question_starts s
  where s.duel_id = did and s.player_id = me and s.idx = n;

  return jsonb_build_object(
    'idx', n,
    'seconds_left', greatest(0, public.duel_time_limit() - extract(epoch from (now() - started)))::int
  );
end;
$$;

-- ---------- Everything the duel page needs (answers only once earned) ----------
create or replace function public.get_duel(did uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  me uuid := auth.uid();
  d public.duels%rowtype;
  other uuid;
begin
  select * into d from public.duels where id = did;
  if not found or me is null or me not in (d.player_a, d.player_b) then
    return null;
  end if;
  other := case when me = d.player_a then d.player_b else d.player_a end;
  if public.is_blocked_pair(me, other) then
    return null;
  end if;

  return jsonb_build_object(
    'id', d.id,
    'kind', d.kind,
    'status', d.status,
    'time_limit', public.duel_time_limit(),
    'other_id', other,
    'other_name', (select p.display_name from public.profiles p where p.id = other),
    'total', array_length(d.question_ids, 1),
    'my_count', (select count(*) from public.duel_answers a where a.duel_id = did and a.player_id = me),
    'their_count', (select count(*) from public.duel_answers a where a.duel_id = did and a.player_id = other),
    'my_score', (select count(*) from public.duel_answers a where a.duel_id = did and a.player_id = me and a.correct),
    'their_score', case when d.status = 'done' then
      (select count(*) from public.duel_answers a where a.duel_id = did and a.player_id = other and a.correct) end,
    'questions', (
      select jsonb_agg(jsonb_build_object(
        'idx', q.ord - 1,
        'question', t.question,
        'choices', (select jsonb_agg(t.choices[o + 1] order by pos) from unnest(perm) with ordinality as x (o, pos)),
        'fandom', f.name,
        'my_choice', case when mine.choice is null then null else array_position(perm, mine.choice::int) - 1 end,
        'timed_out', coalesce(mine.timed_out, false),
        'answered', mine.idx is not null,
        'answer', case when mine.idx is not null or d.status = 'done' then array_position(perm, t.answer_index::int) - 1 end,
        'explanation', case when mine.idx is not null or d.status = 'done' then t.explanation end,
        'their_choice', case when d.status = 'done' and theirs.choice is not null
                             then array_position(perm, theirs.choice::int) - 1 end,
        'their_timed_out', case when d.status = 'done' then coalesce(theirs.timed_out, false) end
      ) order by q.ord)
      from unnest(d.question_ids) with ordinality as q (qid, ord)
      join public.trivia_questions t on t.id = q.qid
      left join public.fandoms f on f.id = t.fandom_id
      left join public.duel_answers mine on mine.duel_id = did and mine.player_id = me and mine.idx = q.ord - 1
      left join public.duel_answers theirs on theirs.duel_id = did and theirs.player_id = other and theirs.idx = q.ord - 1
      cross join lateral (
        select public.seeded_order(did::text || me::text || (q.ord - 1)::text, 4) as perm
      ) p
    )
  );
end;
$$;

-- ---------- Answer my next question (pick = -1 means "time ran out") ----------
create or replace function public.answer_question(did uuid, qidx int, pick int)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  me uuid := auth.uid();
  d public.duels%rowtype;
  other uuid;
  n int;
  ans smallint;
  orig int;
  started timestamptz;
  late boolean := false;
  ok boolean;
begin
  select * into d from public.duels where id = did for update;
  if not found or me is null or me not in (d.player_a, d.player_b) or d.status <> 'active' then
    raise exception 'This game is not open for you';
  end if;
  other := case when me = d.player_a then d.player_b else d.player_a end;
  if public.is_blocked_pair(me, other) then
    raise exception 'This game is not open for you';
  end if;
  if pick is null or pick < -1 or pick > 3 then
    raise exception 'Pick one of the four answers';
  end if;

  select count(*) into n from public.duel_answers a where a.duel_id = did and a.player_id = me;
  if qidx is distinct from n or n >= array_length(d.question_ids, 1) then
    raise exception 'Answer the questions in order';
  end if;

  -- Too slow? (5 seconds of grace for slow connections.)
  select s.started_at into started from public.duel_question_starts s
  where s.duel_id = did and s.player_id = me and s.idx = qidx;
  if pick = -1 or (started is not null and now() - started > make_interval(secs => public.duel_time_limit() + 5)) then
    late := true;
  end if;

  select t.answer_index into ans from public.trivia_questions t where t.id = d.question_ids[qidx + 1];
  if late then
    orig := null;
    ok := false;
  else
    orig := (public.seeded_order(did::text || me::text || qidx::text, 4))[pick + 1];
    ok := orig = ans;
  end if;

  insert into public.duel_answers (duel_id, player_id, idx, choice, correct, timed_out)
  values (did, me, qidx, orig, ok, late);

  if (select count(*) from public.duel_answers a where a.duel_id = did) >= 2 * array_length(d.question_ids, 1) then
    update public.duels set status = 'done', finished_at = now() where id = did;
  end if;

  return jsonb_build_object('correct', ok, 'timed_out', late);
end;
$$;

-- ---------- Latest duel of a kind with a match ----------
drop function if exists public.duel_with(uuid);
create or replace function public.duel_with(other uuid, game text default 'trivia')
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  select jsonb_build_object(
    'id', d.id,
    'status', d.status,
    'my_count', (select count(*) from public.duel_answers a where a.duel_id = d.id and a.player_id = auth.uid()),
    'their_count', (select count(*) from public.duel_answers a where a.duel_id = d.id and a.player_id = other)
  )
  from public.duels d
  where d.kind = game
    and ((d.player_a = auth.uid() and d.player_b = other) or (d.player_a = other and d.player_b = auth.uid()))
    and not public.is_blocked_pair(auth.uid(), other)
  order by d.created_at desc
  limit 1;
$$;

-- ---------- Chat message when a duel ends (now names the game) ----------
create or replace function public.post_duel_result()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  a_name text;
  b_name text;
  a_score int;
  b_score int;
begin
  select display_name into a_name from public.profiles where id = new.player_a;
  select display_name into b_name from public.profiles where id = new.player_b;
  select count(*) into a_score from public.duel_answers where duel_id = new.id and player_id = new.player_a and correct;
  select count(*) into b_score from public.duel_answers where duel_id = new.id and player_id = new.player_b and correct;

  insert into public.messages (sender_id, recipient_id, kind, body)
  values (
    new.player_a, new.player_b, 'system',
    case when new.kind = 'technically' then 'Well, Technically… finished: ' else 'Trivia duel finished: ' end ||
    coalesce(a_name, 'Player 1') || ' ' || a_score || ' – ' || b_score || ' ' || coalesce(b_name, 'Player 2') || '. ' ||
    case when a_score = b_score then 'It''s a tie! Split the snacks.'
         when a_score > b_score then coalesce(b_name, 'Player 2') || ' picks the snack!'
         else coalesce(a_name, 'Player 1') || ' picks the snack!' end
  );
  return new;
end;
$$;

-- =====================================================================
-- Two Truths & a Lie
-- =====================================================================
create table if not exists public.ttl_sets (
  user_id uuid primary key references public.profiles (id) on delete cascade,
  statements text[] not null check (array_length(statements, 1) = 3),
  lie smallint not null check (lie between 0 and 2),
  version int not null default 1,
  updated_at timestamptz not null default now()
);
create table if not exists public.ttl_guesses (
  guesser_id uuid not null references public.profiles (id) on delete cascade,
  target_id uuid not null references public.profiles (id) on delete cascade,
  version int not null,
  pick smallint not null,
  correct boolean not null,
  created_at timestamptz not null default now(),
  primary key (guesser_id, target_id, version)
);
alter table public.ttl_sets enable row level security;    -- no policies: functions only
alter table public.ttl_guesses enable row level security; -- no policies: functions only

-- Save (or rewrite) my three statements. Rewriting lets matches guess again.
create or replace function public.set_my_ttl(s1 text, s2 text, s3 text, lie int)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  me uuid := auth.uid();
  parts text[] := array[btrim(coalesce(s1, '')), btrim(coalesce(s2, '')), btrim(coalesce(s3, ''))];
  i int;
begin
  if me is null or not exists (select 1 from public.profiles where id = me) then
    raise exception 'Make your badge first';
  end if;
  for i in 1..3 loop
    if char_length(parts[i]) < 3 or char_length(parts[i]) > 140 then
      raise exception 'Each statement needs 3 to 140 characters';
    end if;
  end loop;
  if lie is null or lie < 0 or lie > 2 then
    raise exception 'Pick which one is the lie';
  end if;

  insert into public.ttl_sets (user_id, statements, lie)
  values (me, parts, lie)
  on conflict (user_id) do update
    set statements = excluded.statements, lie = excluded.lie,
        version = public.ttl_sets.version + 1, updated_at = now()
    where public.ttl_sets.statements is distinct from excluded.statements
       or public.ttl_sets.lie is distinct from excluded.lie;
end;
$$;

create or replace function public.my_ttl()
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  select jsonb_build_object('statements', statements, 'lie', lie)
  from public.ttl_sets where user_id = auth.uid();
$$;

-- A match's statements in my own shuffled order, plus my guess if I made one.
create or replace function public.ttl_for(target uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  me uuid := auth.uid();
  s public.ttl_sets%rowtype;
  g public.ttl_guesses%rowtype;
  perm int[];
begin
  if me is null or not public.is_match(target) then
    return null;
  end if;
  select * into s from public.ttl_sets where user_id = target;
  if not found then
    return jsonb_build_object('ready', false);
  end if;
  perm := public.seeded_order(target::text || me::text || s.version::text, 3);
  select * into g from public.ttl_guesses
  where guesser_id = me and target_id = target and version = s.version;

  return jsonb_build_object(
    'ready', true,
    'statements', (select jsonb_agg(s.statements[o + 1] order by pos) from unnest(perm) with ordinality as x (o, pos)),
    'guessed', found,
    'my_pick', case when found then array_position(perm, g.pick::int) - 1 end,
    'lie', case when found then array_position(perm, s.lie::int) - 1 end,
    'correct', case when found then g.correct end
  );
end;
$$;

create or replace function public.guess_ttl(target uuid, pick int)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  me uuid := auth.uid();
  s public.ttl_sets%rowtype;
  orig int;
  ok boolean;
  my_name text;
begin
  if me is null or not public.is_match(target) then
    raise exception 'You can only play with your matches';
  end if;
  select * into s from public.ttl_sets where user_id = target;
  if not found then
    raise exception 'They haven''t written theirs yet';
  end if;
  if pick is null or pick < 0 or pick > 2 then
    raise exception 'Pick one of the three';
  end if;
  if exists (select 1 from public.ttl_guesses where guesser_id = me and target_id = target and version = s.version) then
    raise exception 'You already guessed';
  end if;

  orig := (public.seeded_order(target::text || me::text || s.version::text, 3))[pick + 1];
  ok := orig = s.lie;
  insert into public.ttl_guesses (guesser_id, target_id, version, pick, correct)
  values (me, target, s.version, orig, ok);

  select display_name into my_name from public.profiles where id = me;
  insert into public.messages (sender_id, recipient_id, kind, body)
  values (me, target, 'system',
    'Two Truths & a Lie: ' || coalesce(my_name, 'Your match') ||
    case when ok then ' spotted the lie: "' else ' fell for the lie: "' end ||
    s.statements[s.lie + 1] || '"');

  return jsonb_build_object('correct', ok);
end;
$$;

-- =====================================================================
-- This or That
-- =====================================================================
create table if not exists public.tot_items (
  id serial primary key,
  a text not null,
  b text not null,
  unique (a, b)
);
create table if not exists public.tot_answers (
  user_id uuid not null references public.profiles (id) on delete cascade,
  item_id int not null references public.tot_items (id) on delete cascade,
  pick smallint not null check (pick in (0, 1)),
  answered_at timestamptz not null default now(),
  primary key (user_id, item_id)
);
alter table public.tot_items enable row level security;   -- no policies: functions only
alter table public.tot_answers enable row level security; -- no policies: functions only

create or replace function public.tot_next(how_many int default 10)
returns table (id int, a text, b text)
language sql
volatile
security definer
set search_path = public
as $$
  select t.id, t.a, t.b from public.tot_items t
  where not exists (select 1 from public.tot_answers x where x.user_id = auth.uid() and x.item_id = t.id)
  order by random()
  limit greatest(1, least(how_many, 30));
$$;

create or replace function public.tot_progress()
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  select jsonb_build_object(
    'answered', (select count(*) from public.tot_answers where user_id = auth.uid()),
    'total', (select count(*) from public.tot_items)
  );
$$;

create or replace function public.tot_answer(item int, pick int)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is null or not exists (select 1 from public.profiles where id = auth.uid()) then
    raise exception 'Make your badge first';
  end if;
  if pick not in (0, 1) then
    raise exception 'Pick one side';
  end if;
  insert into public.tot_answers (user_id, item_id, pick)
  values (auth.uid(), item, pick)
  on conflict (user_id, item_id) do update set pick = excluded.pick, answered_at = now();
end;
$$;

create or replace function public.tot_reset()
returns void
language sql
security definer
set search_path = public
as $$
  delete from public.tot_answers where user_id = auth.uid();
$$;

-- How much do I agree with a match? Only picks you've both made.
create or replace function public.tot_compare(other uuid)
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  select case when not public.is_match(other) then null else (
    select jsonb_build_object(
      'both', count(*),
      'agree', count(*) filter (where m.pick = o.pick),
      'items', coalesce(jsonb_agg(jsonb_build_object(
        'a', t.a, 'b', t.b, 'mine', m.pick, 'theirs', o.pick
      ) order by (m.pick = o.pick) desc, t.id), '[]'::jsonb)
    )
    from public.tot_answers m
    join public.tot_answers o on o.item_id = m.item_id and o.user_id = other
    join public.tot_items t on t.id = m.item_id
    where m.user_id = auth.uid()
  ) end;
$$;

-- ---------- Access ----------
revoke all on function public.start_duel(uuid, text) from public;
revoke all on function public.open_question(uuid) from public;
revoke all on function public.duel_with(uuid, text) from public;
revoke all on function public.set_my_ttl(text, text, text, int) from public;
revoke all on function public.my_ttl() from public;
revoke all on function public.ttl_for(uuid) from public;
revoke all on function public.guess_ttl(uuid, int) from public;
revoke all on function public.tot_next(int) from public;
revoke all on function public.tot_progress() from public;
revoke all on function public.tot_answer(int, int) from public;
revoke all on function public.tot_reset() from public;
revoke all on function public.tot_compare(uuid) from public;
grant execute on function public.start_duel(uuid, text) to authenticated;
grant execute on function public.open_question(uuid) to authenticated;
grant execute on function public.get_duel(uuid) to authenticated;
grant execute on function public.answer_question(uuid, int, int) to authenticated;
grant execute on function public.duel_with(uuid, text) to authenticated;
grant execute on function public.set_my_ttl(text, text, text, int) to authenticated;
grant execute on function public.my_ttl() to authenticated;
grant execute on function public.ttl_for(uuid) to authenticated;
grant execute on function public.guess_ttl(uuid, int) to authenticated;
grant execute on function public.tot_next(int) to authenticated;
grant execute on function public.tot_progress() to authenticated;
grant execute on function public.tot_answer(int, int) to authenticated;
grant execute on function public.tot_reset() to authenticated;
grant execute on function public.tot_compare(uuid) to authenticated;

-- =====================================================================
-- Content (add more any time; see README)
-- =====================================================================

-- ---------- More trivia ----------
insert into public.trivia_questions (fandom_id, question, choices, answer_index, kind)
select f.id, q.question, q.choices, q.answer_index, 'trivia'
from (values
  ('Supernatural', 'What is the name of Sam and Dean''s father?', array['Bobby', 'John', 'Henry', 'Samuel'], 1),
  ('Supernatural', 'What do hunters pour across doorways to keep demons out?', array['Sugar', 'Sand', 'Salt', 'Silver dust'], 2),
  ('Doctor Who', 'How many hearts does the Doctor have?', array['One', 'Two', 'Three', 'Four'], 1),
  ('Doctor Who', 'What color is the outside of the TARDIS?', array['Blue', 'Red', 'Green', 'Black'], 0),
  ('Star Trek', 'What species is Worf?', array['Romulan', 'Vulcan', 'Ferengi', 'Klingon'], 3),
  ('Star Trek', 'Who captains the USS Voyager?', array['Benjamin Sisko', 'Kathryn Janeway', 'Christopher Pike', 'Jonathan Archer'], 1),
  ('Star Wars', 'What color is Mace Windu''s lightsaber?', array['Green', 'Blue', 'Purple', 'Yellow'], 2),
  ('Star Wars', 'What species is Chewbacca?', array['Wookiee', 'Ewok', 'Gungan', 'Jawa'], 0),
  ('Star Wars', 'What is "Baby Yoda''s" real name in The Mandalorian?', array['Gizmo', 'Yaddle', 'Teeka', 'Grogu'], 3),
  ('Marvel Cinematic Universe', 'Which Infinity Stone sits in Vision''s forehead?', array['Soul Stone', 'Mind Stone', 'Reality Stone', 'Power Stone'], 1),
  ('Marvel Cinematic Universe', 'What is Star-Lord''s real name?', array['Peter Quill', 'Peter Parker', 'Scott Lang', 'Clint Barton'], 0),
  ('The Lord of the Rings', 'How many members are in the Fellowship of the Ring?', array['Seven', 'Eight', 'Nine', 'Ten'], 2),
  ('The Lord of the Rings', 'What was Gollum''s name before the Ring changed him?', array['Déagol', 'Sméagol', 'Gríma', 'Fredegar'], 1),
  ('Harry Potter', 'What position does Harry play in Quidditch?', array['Keeper', 'Chaser', 'Beater', 'Seeker'], 3),
  ('Harry Potter', 'What does the spell "Expelliarmus" do?', array['Disarms an opponent', 'Lights a wand', 'Unlocks doors', 'Summons objects'], 0),
  ('Stranger Things', 'What is the dark alternate dimension in Stranger Things called?', array['The Nether', 'The Shadowlands', 'The Upside Down', 'The Inside Out'], 2),
  ('The Witcher', 'What is the name of Geralt''s adopted daughter?', array['Yennefer', 'Ciri', 'Triss', 'Renfri'], 1),
  ('Game of Thrones / House of the Dragon', 'What is the name of Jon Snow''s direwolf?', array['Nymeria', 'Summer', 'Grey Wind', 'Ghost'], 3),
  ('Firefly', 'What do the Firefly crew call the savage raiders at the edge of space?', array['Reavers', 'Browncoats', 'Purplebellies', 'Drifters'], 0),
  ('The X-Files', 'What does the UFO poster on Mulder''s office wall say?', array['The Truth Is Out There', 'I Want to Believe', 'Trust No One', 'We Are Not Alone'], 1),
  ('Ghostbusters', 'What must you never do with your proton pack streams?', array['Point them up', 'Fire them indoors', 'Cross them', 'Turn them off'], 2),
  ('Back to the Future', 'Which year does Marty McFly first travel back to?', array['1945', '1955', '1965', '1975'], 1),
  ('Jurassic Park', 'Which dinosaur attacks Dennis Nedry?', array['Velociraptor', 'T. rex', 'Compsognathus', 'Dilophosaurus'], 3),
  ('World of Warcraft', 'Which orc Warchief founded the city of Orgrimmar?', array['Thrall', 'Garrosh', 'Grom', 'Vol''jin'], 0),
  ('Final Fantasy', 'What is the name of Cloud''s huge sword?', array['Masamune', 'Buster Sword', 'Ultima Weapon', 'Excalibur'], 1),
  ('The Legend of Zelda', 'What currency does Link collect?', array['Gil', 'Zenny', 'Rupees', 'Bells'], 2),
  ('Pokémon', 'Which Eevee evolution comes from using a Water Stone?', array['Jolteon', 'Flareon', 'Espeon', 'Vaporeon'], 3),
  ('Pokémon', 'Which professor gives you your first Pokémon in Pokémon Red and Blue?', array['Professor Oak', 'Professor Elm', 'Professor Birch', 'Professor Rowan'], 0),
  ('Super Mario', 'What is the name of Mario''s green dinosaur friend?', array['Rex', 'Yoshi', 'Dino', 'Spike'], 1),
  ('Mass Effect', 'What species is Garrus Vakarian?', array['Asari', 'Salarian', 'Turian', 'Krogan'], 2),
  ('The Elder Scrolls', 'Which playable race in Skyrim is cat-like?', array['Argonian', 'Bosmer', 'Orsimer', 'Khajiit'], 3),
  ('Fallout', 'What is the wrist computer you wear in Fallout?', array['Pip-Boy', 'Vault-Tec Watch', 'Holo-Tag', 'Omni-tool'], 0),
  ('Halo', 'Which alien alliance does Master Chief fight in the first Halo games?', array['The Reapers', 'The Covenant', 'The Combine', 'The Locust'], 1),
  ('Minecraft', 'Which tall, dark mob teleports and gets angry if you look at it?', array['Creeper', 'Wither', 'Enderman', 'Phantom'], 2),
  ('Animal Crossing', 'Which cheerful dog is your assistant in New Horizons?', array['Blathers', 'Celeste', 'K.K. Slider', 'Isabelle'], 3),
  ('Baldur''s Gate 3', 'Which Baldur''s Gate 3 companion is a vampire spawn?', array['Astarion', 'Gale', 'Wyll', 'Karlach'], 0),
  ('Elden Ring / Dark Souls', 'What is the name of your spectral steed in Elden Ring?', array['Roach', 'Torrent', 'Epona', 'Agro'], 1),
  ('Resident Evil', 'Which doomed city is overrun in Resident Evil 2 and 3?', array['Silent Hill', 'Racoon Valley', 'Raccoon City', 'Arklay'], 2),
  ('Street Fighter', 'Which fighter is famous for the Spinning Bird Kick?', array['Cammy', 'Ryu', 'Ken', 'Chun-Li'], 3),
  ('Stardew Valley', 'What is the name of the town in Stardew Valley?', array['Pelican Town', 'Oakhaven', 'Zuzu City', 'Mistria'], 0),
  ('Retro Gaming', 'Which company made the original Pac-Man arcade game?', array['Atari', 'Namco', 'Nintendo', 'Sega'], 1),
  ('Dungeons & Dragons', 'In D&D, which class is known for Sneak Attack?', array['Ranger', 'Monk', 'Rogue', 'Bard'], 2),
  ('Dungeons & Dragons', 'What does "DM" stand for in D&D?', array['Dice Manager', 'Dragon Master', 'Damage Modifier', 'Dungeon Master'], 3),
  ('Critical Role', 'What was the name of the party in Critical Role''s second campaign?', array['The Mighty Nein', 'Vox Machina', 'Bells Hells', 'The Crown Keepers'], 0),
  ('Warhammer 40K', 'Who sits on the Golden Throne in Warhammer 40K?', array['Horus', 'The Emperor of Mankind', 'Abaddon', 'Roboute Guilliman'], 1),
  ('Magic: The Gathering', 'In Magic: The Gathering, what do you usually tap to make mana?', array['Creatures', 'Artifacts', 'Lands', 'Enchantments'], 2),
  ('Call of Cthulhu', 'In which sunken city does Cthulhu lie dreaming?', array['Carcosa', 'Kadath', 'Innsmouth', 'R''lyeh'], 3),
  ('Board Games', 'What do you build in Ticket to Ride?', array['Train routes', 'Castles', 'Farms', 'Space stations'], 0),
  ('Naruto', 'Who is Naruto''s rival and closest friend?', array['Kakashi', 'Sasuke', 'Shikamaru', 'Gaara'], 1),
  ('One Piece', 'Who is the swordsman of the Straw Hat Pirates?', array['Sanji', 'Usopp', 'Roronoa Zoro', 'Franky'], 2),
  ('Dragon Ball', 'How many Dragon Balls do you need to summon Shenron?', array['Five', 'Six', 'Eight', 'Seven'], 3),
  ('Attack on Titan', 'What protects humanity from the Titans at the start of the story?', array['Giant walls', 'A magic barrier', 'An ocean', 'Underground cities'], 0),
  ('Sailor Moon', 'What is Sailor Moon''s everyday name?', array['Ami Mizuno', 'Usagi Tsukino', 'Rei Hino', 'Minako Aino'], 1),
  ('Studio Ghibli', 'What is the name of the fire demon in Howl''s Moving Castle?', array['Haku', 'Jiji', 'Calcifer', 'Kodama'], 2),
  ('Cowboy Bebop', 'What is the name of the Bebop crew''s genius corgi?', array['Rocket', 'Biscuit', 'Bandit', 'Ein'], 3),
  ('Fullmetal Alchemist', 'Who is known as the Flame Alchemist?', array['Roy Mustang', 'Alex Armstrong', 'Maes Hughes', 'Izumi Curtis'], 0),
  ('Spider-Man', 'Which newspaper does Peter Parker take photos for?', array['The Daily Planet', 'The Daily Bugle', 'The Gotham Gazette', 'The New York Herald'], 1),
  ('X-Men', 'What metal is bonded to Wolverine''s skeleton?', array['Vibranium', 'Mithril', 'Adamantium', 'Uru'], 2),
  ('Batman', 'What is the name of Gotham''s asylum for supervillains?', array['Blackgate', 'Belle Reve', 'Iron Heights', 'Arkham Asylum'], 3),
  ('DC Comics', 'What is the name of Wonder Woman''s home island?', array['Themyscira', 'Atlantis', 'Oa', 'Apokolips'], 0),
  ('The Hitchhiker''s Guide to the Galaxy', 'What should a hitchhiker always know the whereabouts of?', array['Their map', 'Their towel', 'Their thumb', 'Their fish'], 1),
  ('Discworld', 'Which famously cowardly wizard stars in the first Discworld books?', array['Ridcully', 'Ponder Stibbons', 'Rincewind', 'Twoflower'], 2),
  ('Dune', 'Who is the main character of Dune?', array['Duncan Idaho', 'Leto Atreides', 'Feyd-Rautha', 'Paul Atreides'], 3),
  ('The Wheel of Time', 'What is the name of the Dragon Reborn in The Wheel of Time?', array['Rand al''Thor', 'Mat Cauthon', 'Perrin Aybara', 'Lan Mandragoran'], 0),
  ('The Cosmere', 'Which Brandon Sanderson series stars Kaladin Stormblessed?', array['Mistborn', 'The Stormlight Archive', 'Elantris', 'Warbreaker'], 1),
  ('Percy Jackson', 'Where do young demigods train in Percy Jackson?', array['Mount Olympus', 'Camp Jupiter', 'Camp Half-Blood', 'The Labyrinth'], 2),
  ('Horror', 'What is the name of the clown in Stephen King''s It?', array['Twisty', 'Art', 'Captain Spaulding', 'Pennywise'], 3),
  ('Cryptids', 'Which cryptid is said to roam the forests of the Pacific Northwest?', array['Bigfoot', 'Mothman', 'Chupacabra', 'Jersey Devil'], 0),
  (null, 'In video games, what does "HP" usually stand for?', array['High power', 'Hit points', 'Hero points', 'Health potion'], 1),
  (null, 'Who wrote The Hobbit?', array['C. S. Lewis', 'Terry Pratchett', 'J. R. R. Tolkien', 'Ursula K. Le Guin'], 2),
  (null, 'In the game Portal, what is famously "a lie"?', array['The exit', 'The portal gun', 'The test', 'The cake'], 3),
  (null, 'Which Nintendo handheld had two screens?', array['Nintendo DS', 'Game Boy Advance', 'Virtual Boy', 'Nintendo Switch'], 0),
  (null, 'In online games, what does "AFK" mean?', array['Always fighting knights', 'Away from keyboard', 'Attack from kill zone', 'All friends kicked'], 1),
  (null, 'In chess, which piece can only move diagonally?', array['Rook', 'Knight', 'Bishop', 'King'], 2),
  (null, 'In what year was the first Pokémon game released in Japan?', array['1992', '1994', '1998', '1996'], 3),
  (null, 'Which board game has players buying properties like Boardwalk?', array['Monopoly', 'Clue', 'Risk', 'The Game of Life'], 0)
) as q (fandom_name, question, choices, answer_index)
left join public.fandoms f on f.name = q.fandom_name
where q.fandom_name is null or f.id is not null
on conflict (question) do nothing;

-- ---------- Well, Technically… (choices are the four parts of the
-- statement in reading order; answer_index is the part that's wrong) ----------
insert into public.trivia_questions (fandom_id, question, choices, answer_index, kind, explanation)
select f.id, q.question, q.choices, q.answer_index, 'technically', q.explanation
from (values
  ('Doctor Who', 'The Doctor is a Time Lord from the planet Gallifrey who travels in the TARDIS, disguised as a red telephone box.',
    array['The Doctor is a Time Lord', 'from the planet Gallifrey', 'who travels in the TARDIS', 'disguised as a red telephone box'], 3,
    'Well, technically… the TARDIS is disguised as a blue police box.'),
  ('Star Wars', 'Luke Skywalker was trained by Yoda on the swamp planet Hoth after Obi-Wan''s death on the first Death Star.',
    array['Luke Skywalker was trained by Yoda', 'on the swamp planet Hoth', 'after Obi-Wan''s death', 'on the first Death Star'], 1,
    'Well, technically… Yoda trained Luke on Dagobah. Hoth is the ice planet.'),
  ('The Lord of the Rings', 'Frodo inherits the One Ring from the wizard Gandalf and carries it to Mount Doom with his gardener Sam.',
    array['Frodo inherits the One Ring', 'from the wizard Gandalf', 'and carries it to Mount Doom', 'with his gardener Sam'], 1,
    'Well, technically… Frodo inherits the Ring from Bilbo.'),
  ('Harry Potter', 'Hermione Granger is sorted into Ravenclaw and becomes friends with Harry and Ron after they save her from a troll.',
    array['Hermione Granger', 'is sorted into Ravenclaw', 'and becomes friends with Harry and Ron', 'after they save her from a troll'], 1,
    'Well, technically… Hermione is a Gryffindor.'),
  ('Star Trek', 'Spock is half-human and half-Vulcan and serves as science officer aboard the USS Enterprise under Captain Jean-Luc Picard.',
    array['Spock is half-human and half-Vulcan', 'and serves as science officer', 'aboard the USS Enterprise', 'under Captain Jean-Luc Picard'], 3,
    'Well, technically… Spock served under Captain James T. Kirk.'),
  ('Marvel Cinematic Universe', 'Tony Stark builds his first Iron Man suit in a cave in Wakanda using a box of scraps, with help from Ho Yinsen.',
    array['Tony Stark builds his first Iron Man suit', 'in a cave in Wakanda', 'using a box of scraps', 'with help from Ho Yinsen'], 1,
    'Well, technically… the cave was in Afghanistan.'),
  ('Supernatural', 'The angel Castiel rescues Dean from Hell and leaves a handprint on Sam''s shoulder.',
    array['The angel Castiel', 'rescues Dean from Hell', 'and leaves a handprint', 'on Sam''s shoulder'], 3,
    'Well, technically… the handprint is on Dean''s shoulder.'),
  ('The Legend of Zelda', 'In most Zelda games you play as Princess Zelda, exploring the kingdom of Hyrule to stop Ganon.',
    array['In most Zelda games', 'you play as Princess Zelda', 'exploring the kingdom of Hyrule', 'to stop Ganon'], 1,
    'Well, technically… you play as Link. Zelda is the princess.'),
  ('Pokémon', 'Pikachu is an Electric-type that evolves into Raichu with a Water Stone and is Ash''s partner.',
    array['Pikachu is an Electric-type', 'that evolves into Raichu', 'with a Water Stone', 'and is Ash''s partner'], 2,
    'Well, technically… Pikachu evolves with a Thunder Stone.'),
  ('Super Mario', 'Mario is a plumber whose brother is Wario, and he rescues Princess Peach from Bowser.',
    array['Mario is a plumber', 'whose brother is Wario', 'and he rescues Princess Peach', 'from Bowser'], 1,
    'Well, technically… Mario''s brother is Luigi. Wario is his rival.'),
  ('World of Warcraft', 'Thrall is an orc shaman who led the Alliance and founded Orgrimmar, named after Orgrim Doomhammer.',
    array['Thrall is an orc shaman', 'who led the Alliance', 'and founded Orgrimmar', 'named after Orgrim Doomhammer'], 1,
    'Well, technically… Thrall led the Horde.'),
  ('Final Fantasy', 'In Final Fantasy VII, Cloud Strife carries the Buster Sword and fights Shinra alongside Tifa and Barret to stop Kefka.',
    array['Cloud Strife carries the Buster Sword', 'and fights Shinra', 'alongside Tifa and Barret', 'to stop Kefka'], 3,
    'Well, technically… FFVII''s villain is Sephiroth. Kefka is from Final Fantasy VI.'),
  ('Dungeons & Dragons', 'In D&D, rolling a natural 20 on an attack roll is a critical hit, which triples your damage dice.',
    array['In D&D, rolling a natural 20', 'on an attack roll', 'is a critical hit', 'which triples your damage dice'], 3,
    'Well, technically… a critical hit doubles your damage dice in 5th edition.'),
  ('Critical Role', 'Critical Role''s first campaign followed Vox Machina, with Brennan Lee Mulligan as the Dungeon Master.',
    array['Critical Role''s first campaign', 'followed Vox Machina', 'with Brennan Lee Mulligan', 'as the Dungeon Master'], 2,
    'Well, technically… Matthew Mercer is Critical Role''s DM. Brennan runs Dimension 20.'),
  ('Dune', 'Paul Atreides moves with his family to Arrakis, the desert planet that produces the spice called sapho.',
    array['Paul Atreides moves with his family', 'to Arrakis', 'the desert planet that produces', 'the spice called sapho'], 3,
    'Well, technically… the spice is melange. Sapho is the juice Mentats drink.'),
  ('The Hitchhiker''s Guide to the Galaxy', 'Arthur Dent escapes Earth''s destruction with his friend Zaphod Beeblebrox, who turns out to be an alien.',
    array['Arthur Dent escapes', 'Earth''s destruction', 'with his friend Zaphod Beeblebrox', 'who turns out to be an alien'], 2,
    'Well, technically… Arthur escapes with Ford Prefect.'),
  ('Batman', 'Bruce Wayne becomes Batman after his parents are killed in Crime Alley in Metropolis, and he is raised by Alfred.',
    array['Bruce Wayne becomes Batman', 'after his parents are killed', 'in Crime Alley in Metropolis', 'and he is raised by Alfred'], 2,
    'Well, technically… Crime Alley is in Gotham City. Metropolis is Superman''s city.'),
  ('Spider-Man', 'Peter Parker gets his powers from a radioactive spider bite and learns from Uncle Ben that with great power comes great money.',
    array['Peter Parker gets his powers', 'from a radioactive spider bite', 'and learns from Uncle Ben', 'that with great power comes great money'], 3,
    'Well, technically… with great power comes great responsibility.'),
  ('X-Men', 'Professor X founded the X-Men and runs a school in New York, while his old friend Magneto controls fire.',
    array['Professor X founded the X-Men', 'and runs a school in New York', 'while his old friend Magneto', 'controls fire'], 3,
    'Well, technically… Magneto controls magnetism and metal.'),
  ('DC Comics', 'Superman was sent to Earth from the planet Krypton and is classically weakened by red kryptonite.',
    array['Superman was sent to Earth', 'from the planet Krypton', 'and is classically weakened', 'by red kryptonite'], 3,
    'Well, technically… Superman''s classic weakness is green kryptonite.'),
  ('Studio Ghibli', 'In Spirited Away, Chihiro''s parents turn into frogs after eating food meant for the spirits.',
    array['In Spirited Away', 'Chihiro''s parents', 'turn into frogs', 'after eating food meant for the spirits'], 2,
    'Well, technically… Chihiro''s parents turn into pigs.'),
  ('Naruto', 'Naruto Uzumaki has the Nine-Tailed Fox sealed inside him and dreams of becoming Kazekage.',
    array['Naruto Uzumaki', 'has the Nine-Tailed Fox', 'sealed inside him', 'and dreams of becoming Kazekage'], 3,
    'Well, technically… Naruto wants to be Hokage. The Kazekage leads the Hidden Sand.'),
  ('One Piece', 'Monkey D. Luffy ate the Gum-Gum Fruit, which made his body stretch like rubber and made him unable to drown.',
    array['Monkey D. Luffy ate the Gum-Gum Fruit', 'which made his body', 'stretch like rubber', 'and made him unable to drown'], 3,
    'Well, technically… Devil Fruit users can''t swim at all.'),
  ('Dragon Ball', 'Goku was sent to Earth as a baby, raised by Grandpa Gohan, and going Super Saiyan turns his hair green.',
    array['Goku was sent to Earth as a baby', 'raised by Grandpa Gohan', 'and going Super Saiyan', 'turns his hair green'], 3,
    'Well, technically… going Super Saiyan turns Goku''s hair gold.'),
  ('Sailor Moon', 'Usagi Tsukino transforms into Sailor Moon with help from her talking cat Artemis to fight the Dark Kingdom.',
    array['Usagi Tsukino transforms into Sailor Moon', 'with help from her talking cat Artemis', 'to fight', 'the Dark Kingdom'], 1,
    'Well, technically… Usagi''s cat is Luna. Artemis is Minako''s.'),
  ('Game of Thrones / House of the Dragon', 'Daenerys Targaryen hatches three dragons named Drogon, Rhaegal and Ghost.',
    array['Daenerys Targaryen', 'hatches three dragons', 'named Drogon, Rhaegal', 'and Ghost'], 3,
    'Well, technically… the third dragon is Viserion. Ghost is Jon Snow''s direwolf.'),
  ('Stranger Things', 'When Will Byers vanishes into the Upside Down, his mom Joyce talks to him through a TV set.',
    array['When Will Byers vanishes', 'into the Upside Down', 'his mom Joyce talks to him', 'through a TV set'], 3,
    'Well, technically… Joyce talks to Will through Christmas lights.'),
  ('Back to the Future', 'Doc Brown''s time machine is built from a DeLorean and needs 1.21 gigawatts and a speed of 99 mph.',
    array['Doc Brown''s time machine', 'is built from a DeLorean', 'and needs 1.21 gigawatts', 'and a speed of 99 mph'], 3,
    'Well, technically… the DeLorean needs to hit 88 mph.'),
  ('Ghostbusters', 'The Ghostbusters set up shop in an old firehouse and battle Gozer, who appears as a giant Michelin Man.',
    array['The Ghostbusters set up shop', 'in an old firehouse', 'and battle Gozer', 'who appears as a giant Michelin Man'], 3,
    'Well, technically… Gozer appears as the Stay Puft Marshmallow Man.'),
  ('Jurassic Park', 'In Jurassic Park, scientists clone dinosaurs from DNA found in mosquitoes preserved in ice.',
    array['In Jurassic Park', 'scientists clone dinosaurs', 'from DNA found in mosquitoes', 'preserved in ice'], 3,
    'Well, technically… the mosquitoes were preserved in amber.'),
  ('Halo', 'Master Chief is a Spartan soldier whose AI partner is Cortana, and his real name is Commander Shepard.',
    array['Master Chief is a Spartan soldier', 'whose AI partner is Cortana', 'and his real name', 'is Commander Shepard'], 3,
    'Well, technically… Master Chief is John-117. Shepard is from Mass Effect.'),
  ('Minecraft', 'In Minecraft, Creepers explode and you build a portal to the Nether out of glowstone.',
    array['In Minecraft', 'Creepers explode', 'and you build a portal to the Nether', 'out of glowstone'], 3,
    'Well, technically… Nether portals are made of obsidian.'),
  ('The Elder Scrolls', 'In Skyrim, you play the Dragonborn, who absorbs dragon souls to learn Shouts in the province of Morrowind.',
    array['In Skyrim, you play the Dragonborn', 'who absorbs dragon souls', 'to learn Shouts', 'in the province of Morrowind'], 3,
    'Well, technically… Skyrim takes place in the province of Skyrim.'),
  ('Mass Effect', 'Commander Shepard captains the Normandy and battles the ancient machines called the Covenant.',
    array['Commander Shepard', 'captains the Normandy', 'and battles the ancient machines', 'called the Covenant'], 3,
    'Well, technically… they''re the Reapers. The Covenant is from Halo.'),
  ('The Witcher', 'Geralt''s adopted daughter Ciri has Elder Blood and can travel between worlds on her horse Roach.',
    array['Geralt''s adopted daughter Ciri', 'has Elder Blood', 'and can travel between worlds', 'on her horse Roach'], 3,
    'Well, technically… Roach is Geralt''s horse. Ciri rides Kelpie.'),
  ('Firefly', 'Malcolm Reynolds captains the ship Serenity after fighting for the Alliance in the Unification War.',
    array['Malcolm Reynolds', 'captains the ship Serenity', 'after fighting for the Alliance', 'in the Unification War'], 2,
    'Well, technically… Mal fought for the Independents, the Browncoats, against the Alliance.'),
  ('Discworld', 'The Discworld rests on four elephants standing on the giant turtle Great A''Tuin, who swims through the ocean.',
    array['The Discworld rests on four elephants', 'standing on the giant turtle', 'Great A''Tuin', 'who swims through the ocean'], 3,
    'Well, technically… Great A''Tuin swims through space.'),
  ('Retro Gaming', 'Pac-Man was made by Namco, and the ghosts are named Blinky, Pinky, Inky and Bowser.',
    array['Pac-Man was made by Namco', 'and the ghosts are named', 'Blinky, Pinky, Inky', 'and Bowser'], 3,
    'Well, technically… the fourth ghost is Clyde.'),
  ('Animal Crossing', 'In Animal Crossing, Tom Nook sells you a house and the owl Isabelle runs the museum.',
    array['In Animal Crossing', 'Tom Nook sells you a house', 'and the owl Isabelle', 'runs the museum'], 2,
    'Well, technically… the museum owl is Blathers. Isabelle is a dog.'),
  ('Elden Ring / Dark Souls', 'In Elden Ring you play a Tarnished, riding the spectral steed Torrent across Lordran.',
    array['In Elden Ring', 'you play a Tarnished', 'riding the spectral steed Torrent', 'across Lordran'], 3,
    'Well, technically… Elden Ring is set in the Lands Between. Lordran is from Dark Souls.'),
  (null, 'The Hobbit was written by C. S. Lewis, and Bilbo finds the One Ring in Gollum''s cave under the Misty Mountains.',
    array['The Hobbit was written by C. S. Lewis', 'and Bilbo finds the One Ring', 'in Gollum''s cave', 'under the Misty Mountains'], 0,
    'Well, technically… J. R. R. Tolkien wrote The Hobbit.'),
  (null, 'In the original Star Wars, Han Solo brags that the Millennium Falcon made the Kessel Run in less than twelve hours.',
    array['In the original Star Wars', 'Han Solo brags', 'that the Millennium Falcon made the Kessel Run', 'in less than twelve hours'], 3,
    'Well, technically… he said less than twelve parsecs.'),
  (null, 'Mary Shelley wrote Frankenstein, in which the monster is named Frankenstein.',
    array['Mary Shelley', 'wrote Frankenstein', 'in which the monster', 'is named Frankenstein'], 3,
    'Well, technically… Victor Frankenstein is the scientist. The creature has no name.'),
  (null, 'In Tetris, every piece is made of five blocks, and clearing four lines at once is called a Tetris.',
    array['In Tetris', 'every piece is made of five blocks', 'and clearing four lines at once', 'is called a Tetris'], 1,
    'Well, technically… Tetris pieces have four blocks each.')
) as q (fandom_name, question, choices, answer_index, explanation)
left join public.fandoms f on f.name = q.fandom_name
where q.fandom_name is null or f.id is not null
on conflict (question) do nothing;

-- ---------- This or That ----------
insert into public.tot_items (a, b) values
  ('Jedi', 'Sith'), ('Tabletop games', 'Video games'), ('Marvel', 'DC'), ('Star Wars', 'Star Trek'),
  ('Hero', 'Villain'), ('Make my own cosplay', 'Buy my cosplay'), ('Read the book first', 'Watch the movie first'),
  ('Co-op', 'PvP'), ('Healer', 'Tank'), ('Wizard', 'Warrior'), ('Elves', 'Dwarves'), ('Console', 'PC'),
  ('Dragons', 'Robots'), ('Night owl', 'Early bird'), ('Spoilers are fine', 'No spoilers ever'), ('Subbed', 'Dubbed'),
  ('Pirate', 'Ninja'), ('Zombies', 'Vampires'), ('Time travel', 'Teleportation'), ('Sci-fi', 'Fantasy'),
  ('Board game night', 'Movie marathon'), ('Panels', 'Artist alley'), ('Hogwarts', 'Starfleet Academy'),
  ('Coffee', 'Tea'), ('Main quest', 'Side quests'), ('Speedrun', '100% completion'), ('Lightsaber', 'Magic wand'),
  ('Hobbit hole', 'Starship cabin'), ('Cozy games', 'Horror games'), ('Open world', 'Story-driven'),
  ('Paper books', 'E-books'), ('Superman', 'Batman'), ('Rewatch a favorite', 'Start a new show'),
  ('Retro games', 'New releases'), ('Play the hero', 'Play the sidekick'), ('Dice goblin', 'One lucky set'),
  ('Character creator for hours', 'Default look, let''s go'), ('Pizza at game night', 'Tacos at game night'),
  ('Con with friends', 'Con solo adventure'), ('Mage tower', 'Space station')
on conflict (a, b) do nothing;
