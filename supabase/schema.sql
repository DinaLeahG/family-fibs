-- =====================================================================
-- Family Fibs — Supabase schema
-- Paste this whole file into Supabase → SQL Editor → New query → Run.
-- It only touches its own fib_* tables and functions, so it is safe in a
-- Supabase project shared with other sites. Re-running it deletes all games.
--
-- Security model
--   * No logins. Whoever creates a game gets a secret host key; each team
--     that joins gets a secret team key. Both are kept in the browser.
--   * Nobody can read the tables directly. Everything goes through the
--     fib_* functions below, which check the keys and never reveal the
--     real answer until the reveal.
--
-- Points: 5 for picking the real answer, 3 for every other team that
-- picks your fake. Answers and votes close with a 10-second countdown.
-- =====================================================================

drop table if exists public.fib_votes, public.fib_answers, public.fib_teams,
                     public.fib_questions, public.fib_games cascade;
drop function if exists public.fib_join(text, text);

create table public.fib_games (
  id          uuid primary key default gen_random_uuid(),
  code        text not null unique,
  host_key    uuid not null default gen_random_uuid(),
  title       text not null default '' check (char_length(title) <= 80),
  stage       text not null default 'lobby' check (stage in ('lobby', 'write', 'vote', 'reveal', 'done')),
  q_index     int  not null default 0,     -- current question (0-based position)
  scored_upto int  not null default -1,    -- questions at or before this position count toward scores
  deadline    timestamptz,                 -- countdown: answers/votes close at this time
  updated_at  timestamptz not null default now(),
  created_at  timestamptz not null default now()
);

create table public.fib_questions (
  id       uuid primary key default gen_random_uuid(),
  game_id  uuid not null references public.fib_games(id) on delete cascade,
  position int  not null,
  prompt   text not null check (char_length(trim(prompt)) between 1 and 300),
  answer   text not null check (char_length(trim(answer)) between 1 and 100),
  unique (game_id, position)
);

create table public.fib_teams (
  id        uuid primary key default gen_random_uuid(),
  game_id   uuid not null references public.fib_games(id) on delete cascade,
  name      text not null check (char_length(trim(name)) between 1 and 30),
  icon      text not null,
  team_key  uuid not null default gen_random_uuid(),
  joined_at timestamptz not null default now()
);
create unique index fib_teams_name_uidx on public.fib_teams (game_id, lower(trim(name)));
create unique index fib_teams_icon_uidx on public.fib_teams (game_id, icon);

-- A team's fake answer to one question.
create table public.fib_answers (
  id          uuid primary key default gen_random_uuid(),
  question_id uuid not null references public.fib_questions(id) on delete cascade,
  team_id     uuid not null references public.fib_teams(id) on delete cascade,
  body        text not null check (char_length(trim(body)) between 1 and 100),
  unique (question_id, team_id)
);

-- A team's vote: choice is a fib_answers.id, or the question's own id for the real answer.
create table public.fib_votes (
  question_id uuid not null references public.fib_questions(id) on delete cascade,
  team_id     uuid not null references public.fib_teams(id) on delete cascade,
  choice      uuid not null,
  primary key (question_id, team_id)
);

alter table public.fib_games     enable row level security;
alter table public.fib_questions enable row level security;
alter table public.fib_teams     enable row level security;
alter table public.fib_answers   enable row level security;
alter table public.fib_votes     enable row level security;
revoke all on public.fib_games, public.fib_questions, public.fib_teams,
              public.fib_answers, public.fib_votes from anon, authenticated;

-- =====================================================================
-- Helpers (not callable from the site)
-- =====================================================================

-- "The Cat!" and "the cat" count as the same answer.
create or replace function public.fib_norm(t text) returns text language sql immutable as $$
  select regexp_replace(lower(coalesce(t, '')), '[[:space:][:punct:]]+', '', 'g');
$$;

-- Team icons (keep in sync with ICONS in common.js). One team per icon, so this caps a game at 24 teams.
create or replace function public.fib_icons() returns text[] language sql immutable as $$
  select array['🦊','🐼','🐸','🦁','🐯','🐨','🐵','🦄','🐙','🦖','🐝','🦉',
               '🐧','🐢','🦩','🐳','🍕','🌮','🍩','🍉','🚀','🎸','👑','🔥'];
$$;

-- p_questions = [{"prompt": "...", "answer": "..."}, ...]
create or replace function public.fib_put_questions(p_game uuid, p_questions jsonb)
returns void language plpgsql security definer set search_path = public as $$
begin
  if (case when jsonb_typeof(p_questions) = 'array' then jsonb_array_length(p_questions) not between 1 and 100 else true end) then
    raise exception 'Add between 1 and 100 questions';
  end if;
  delete from public.fib_questions where game_id = p_game;
  insert into public.fib_questions (game_id, position, prompt, answer)
  select p_game, (e.n - 1)::int, trim(e.q->>'prompt'), trim(e.q->>'answer')
  from jsonb_array_elements(p_questions) with ordinality as e(q, n);
exception when check_violation or not_null_violation then
  raise exception 'Every question needs a question (up to 300 characters) and a real answer (up to 100)';
end $$;

-- When the countdown has run out, close answers (→ vote) or votes (→ reveal).
-- The WHERE clause makes this safe when several screens call it at once.
create or replace function public.fib_tick(p_game uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.fib_games
     set stage       = case stage when 'write' then 'vote' else 'reveal' end,
         scored_upto = case when stage = 'vote' then q_index else scored_upto end,
         deadline    = null,
         updated_at  = now()
   where id = p_game and stage in ('write', 'vote') and deadline is not null and deadline <= now();
end $$;

-- Start the 10-second countdown (if it isn't running already).
create or replace function public.fib_start_clock(p_game uuid)
returns void language sql security definer set search_path = public as $$
  update public.fib_games set deadline = now() + interval '10 seconds', updated_at = now()
  where id = p_game and stage in ('write', 'vote') and deadline is null;
$$;

-- The game for a code, moved on first if its countdown has run out.
create or replace function public.fib_game(p_code text) returns public.fib_games
language plpgsql security definer set search_path = public as $$
declare g public.fib_games;
begin
  select * into g from public.fib_games where code = upper(trim(p_code));
  if g.deadline is not null and g.deadline <= now() then
    perform public.fib_tick(g.id);
    select * into g from public.fib_games where id = g.id;
  end if;
  return g;
end $$;

create or replace function public.fib_host_game(p_code text, p_key uuid) returns public.fib_games
language plpgsql security definer set search_path = public as $$
declare g public.fib_games;
begin
  g := public.fib_game(p_code);
  if g.id is null or g.host_key is distinct from p_key then raise exception 'Host link not valid for this game'; end if;
  return g;
end $$;

-- =====================================================================
-- Host
-- =====================================================================

create or replace function public.fib_create_game(p_title text, p_questions jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare g public.fib_games; c text; letters text := 'ABCDEFGHJKLMNPQRSTUVWXYZ';
begin
  if (select count(*) from public.fib_games where created_at > now() - interval '1 hour') >= 50 then
    raise exception 'Too many new games right now. Try again later.';
  end if;
  loop
    c := '';
    for i in 1..4 loop c := c || substr(letters, 1 + floor(random() * length(letters))::int, 1); end loop;
    exit when not exists (select 1 from public.fib_games where code = c);
  end loop;
  insert into public.fib_games (code, title) values (c, left(trim(coalesce(p_title, '')), 80)) returning * into g;
  perform public.fib_put_questions(g.id, p_questions);
  return jsonb_build_object('code', g.code, 'host_key', g.host_key);
end $$;

-- Replace the question list (only before the game starts).
create or replace function public.fib_set_questions(p_code text, p_key uuid, p_title text, p_questions jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare g public.fib_games;
begin
  g := public.fib_host_game(p_code, p_key);
  if g.stage <> 'lobby' then raise exception 'Questions can only be changed before the game starts'; end if;
  perform public.fib_put_questions(g.id, p_questions);
  update public.fib_games set title = left(trim(coalesce(p_title, '')), 80), updated_at = now() where id = g.id;
end $$;

-- The host's big button:
--   lobby  → start the first question
--   write / vote → start the 10-second countdown; pressed again during it, skip the wait
--   reveal → next question, or the final results after the last one
create or replace function public.fib_next(p_code text, p_key uuid)
returns void language plpgsql security definer set search_path = public as $$
declare g public.fib_games; total int;
begin
  g := public.fib_host_game(p_code, p_key);
  select count(*) into total from public.fib_questions where game_id = g.id;
  if g.stage = 'lobby' then
    if total = 0 then raise exception 'Add some questions first'; end if;
    if (select count(*) from public.fib_teams where game_id = g.id) < 2 then raise exception 'Wait for at least 2 teams to join'; end if;
    update public.fib_games set stage = 'write', q_index = 0, deadline = null where id = g.id;
  elsif g.stage in ('write', 'vote') then
    if g.deadline is null then
      perform public.fib_start_clock(g.id);
    else
      update public.fib_games set deadline = now() where id = g.id;
      perform public.fib_tick(g.id);
    end if;
  elsif g.stage = 'reveal' then
    if g.q_index + 1 < total then
      update public.fib_games set stage = 'write', q_index = g.q_index + 1, deadline = null where id = g.id;
    else
      update public.fib_games set stage = 'done', deadline = null where id = g.id;
    end if;
  end if;
  update public.fib_games set updated_at = now() where id = g.id;
end $$;

-- End early: scores keep only the questions already revealed.
create or replace function public.fib_end(p_code text, p_key uuid)
returns void language plpgsql security definer set search_path = public as $$
declare g public.fib_games;
begin
  g := public.fib_host_game(p_code, p_key);
  update public.fib_games set stage = 'done', deadline = null, updated_at = now() where id = g.id;
end $$;

create or replace function public.fib_remove_team(p_code text, p_key uuid, p_team uuid)
returns void language plpgsql security definer set search_path = public as $$
declare g public.fib_games;
begin
  g := public.fib_host_game(p_code, p_key);
  delete from public.fib_teams where id = p_team and game_id = g.id;
  update public.fib_games set updated_at = now() where id = g.id;
end $$;

-- =====================================================================
-- Teams
-- =====================================================================

create or replace function public.fib_join(p_code text, p_name text, p_icon text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare g public.fib_games; t public.fib_teams; n text := trim(coalesce(p_name, ''));
begin
  g := public.fib_game(p_code);
  if g.id is null then raise exception 'No game with that code'; end if;
  if g.stage = 'done' then raise exception 'This game has ended'; end if;
  if n = '' or char_length(n) > 30 then raise exception 'Team name must be 1 to 30 characters'; end if;
  if p_icon is null or not (p_icon = any(public.fib_icons())) then raise exception 'Pick an icon for your team'; end if;
  if exists (select 1 from public.fib_teams where game_id = g.id and lower(trim(name)) = lower(n)) then
    raise exception 'That team name is taken. Pick another.';
  end if;
  if exists (select 1 from public.fib_teams where game_id = g.id and icon = p_icon) then
    raise exception 'That icon is taken. Pick another.';
  end if;
  if (select count(*) from public.fib_teams where game_id = g.id) >= 24 then raise exception 'This game is full'; end if;
  begin
    insert into public.fib_teams (game_id, name, icon) values (g.id, n, p_icon) returning * into t;
  exception when unique_violation then
    raise exception 'That name or icon was just taken. Pick another.';
  end;
  update public.fib_games set updated_at = now() where id = g.id;
  return jsonb_build_object('team_id', t.id, 'team_key', t.team_key, 'name', t.name, 'icon', t.icon);
end $$;

-- Change your own team's name and icon (any time before the game ends).
create or replace function public.fib_rename(p_code text, p_key uuid, p_name text, p_icon text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare g public.fib_games; me public.fib_teams; n text := trim(coalesce(p_name, ''));
begin
  g := public.fib_game(p_code);
  if g.id is null then raise exception 'Game not found'; end if;
  select * into me from public.fib_teams where game_id = g.id and team_key = p_key;
  if me.id is null then raise exception 'Your team is no longer in this game. Join again.'; end if;
  if g.stage = 'done' then raise exception 'This game has ended'; end if;
  if n = '' or char_length(n) > 30 then raise exception 'Team name must be 1 to 30 characters'; end if;
  if p_icon is null or not (p_icon = any(public.fib_icons())) then raise exception 'Pick an icon for your team'; end if;
  if exists (select 1 from public.fib_teams where game_id = g.id and id <> me.id and lower(trim(name)) = lower(n)) then
    raise exception 'That team name is taken. Pick another.';
  end if;
  if exists (select 1 from public.fib_teams where game_id = g.id and id <> me.id and icon = p_icon) then
    raise exception 'That icon is taken. Pick another.';
  end if;
  begin
    update public.fib_teams set name = n, icon = p_icon where id = me.id;
  exception when unique_violation then
    raise exception 'That name or icon was just taken. Pick another.';
  end;
  update public.fib_games set updated_at = now() where id = g.id;
  return jsonb_build_object('name', n, 'icon', p_icon);
end $$;

-- Private: the team for a key, plus the current question while answers or votes are open.
create or replace function public.fib_team_turn(p_code text, p_key uuid, p_stage text,
  out g public.fib_games, out me public.fib_teams, out q public.fib_questions)
language plpgsql security definer set search_path = public as $$
begin
  g := public.fib_game(p_code);
  if g.id is null then raise exception 'Game not found'; end if;
  select * into me from public.fib_teams where game_id = g.id and team_key = p_key;
  if me.id is null then raise exception 'Your team is no longer in this game. Join again.'; end if;
  if g.stage <> p_stage then
    raise exception '%', case p_stage when 'write' then 'Too late! Answers are closed.' else 'Too late! Voting is closed.' end;
  end if;
  select * into q from public.fib_questions where game_id = g.id and position = g.q_index;
end $$;

create or replace function public.fib_answer(p_code text, p_key uuid, p_text text)
returns void language plpgsql security definer set search_path = public as $$
declare r record; t text := trim(coalesce(p_text, ''));
begin
  select * into r from public.fib_team_turn(p_code, p_key, 'write');
  if t = '' then raise exception 'Write an answer first'; end if;
  if char_length(t) > 100 then raise exception 'Keep it under 100 characters'; end if;
  if public.fib_norm(t) <> '' and public.fib_norm(t) = public.fib_norm((r.q).answer) then
    raise exception 'That''s the real answer! Write a fake one to fool the others.';
  end if;
  if exists (select 1 from public.fib_answers a where a.question_id = (r.q).id and a.team_id <> (r.me).id
             and public.fib_norm(a.body) = public.fib_norm(t)) then
    raise exception 'Another team already wrote that. Try something different.';
  end if;
  insert into public.fib_answers (question_id, team_id, body) values ((r.q).id, (r.me).id, t)
  on conflict (question_id, team_id) do update set body = excluded.body;
  -- Everyone's in: start the countdown.
  if (select count(*) from public.fib_answers where question_id = (r.q).id)
     >= (select count(*) from public.fib_teams where game_id = (r.g).id) then
    perform public.fib_start_clock((r.g).id);
  end if;
  update public.fib_games set updated_at = now() where id = (r.g).id;
end $$;

create or replace function public.fib_vote(p_code text, p_key uuid, p_choice uuid)
returns void language plpgsql security definer set search_path = public as $$
declare r record; author uuid;
begin
  select * into r from public.fib_team_turn(p_code, p_key, 'vote');
  if p_choice is distinct from (r.q).id then
    select team_id into author from public.fib_answers where id = p_choice and question_id = (r.q).id;
    if author is null then raise exception 'That answer is not part of this question'; end if;
    if author = (r.me).id then raise exception 'You can''t vote for your own answer'; end if;
  end if;
  insert into public.fib_votes (question_id, team_id, choice) values ((r.q).id, (r.me).id, p_choice)
  on conflict (question_id, team_id) do update set choice = excluded.choice;
  -- Everyone's voted: start the countdown.
  if (select count(*) from public.fib_votes where question_id = (r.q).id)
     >= (select count(*) from public.fib_teams where game_id = (r.g).id) then
    perform public.fib_start_clock((r.g).id);
  end if;
  update public.fib_games set updated_at = now() where id = (r.g).id;
end $$;

-- =====================================================================
-- Game state for one screen. p_key is a team key, the host key, or null.
-- =====================================================================

create or replace function public.fib_state(p_code text, p_key uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  pts_truth constant int := 5;
  pts_fool  constant int := 3;
  g public.fib_games; q public.fib_questions; me public.fib_teams;
  is_host boolean; total int; teams jsonb; choices jsonb; result jsonb;
begin
  g := public.fib_game(p_code);
  if g.id is null then return null; end if;
  is_host := p_key is not null and p_key = g.host_key;
  if not is_host and p_key is not null then
    select * into me from public.fib_teams where game_id = g.id and team_key = p_key;
  end if;
  select count(*) into total from public.fib_questions where game_id = g.id;
  if g.stage in ('write', 'vote', 'reveal') then
    select * into q from public.fib_questions where game_id = g.id and position = g.q_index;
  end if;

  -- Per-team stats over the revealed questions: correct guesses, fakes fallen for, teams fooled.
  with scored as (
    select id from public.fib_questions where game_id = g.id and position <= g.scored_upto
  ), vv as (
    select v.team_id as voter, v.question_id as qid, (v.choice = v.question_id) as truth, a.team_id as author
    from public.fib_votes v join scored s on s.id = v.question_id
    left join public.fib_answers a on a.id = v.choice and a.question_id = v.question_id
  ), stats as (
    select t.id, t.name, t.icon,
      (select count(*) from vv where vv.voter = t.id and vv.truth)::int as correct,
      (select count(*) from vv where vv.voter = t.id and vv.author is not null)::int as fell,
      (select count(*) from vv where vv.author = t.id and vv.voter <> t.id)::int as fooled,
      (select count(*) from vv where vv.voter = t.id and vv.truth and vv.qid = q.id)::int as correct_now,
      (select count(*) from vv where vv.author = t.id and vv.voter <> t.id and vv.qid = q.id)::int as fooled_now,
      case g.stage
        when 'write' then exists (select 1 from public.fib_answers a where a.question_id = q.id and a.team_id = t.id)
        when 'vote'  then exists (select 1 from public.fib_votes v where v.question_id = q.id and v.team_id = t.id)
        else false end as done
    from public.fib_teams t where t.game_id = g.id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', id, 'name', name, 'icon', icon,
           'score', correct * pts_truth + fooled * pts_fool,
           'gained', case when g.stage = 'reveal' then correct_now * pts_truth + fooled_now * pts_fool else 0 end,
           'correct', correct, 'fell', fell, 'fooled', fooled, 'done', done)
         order by correct * pts_truth + fooled * pts_fool desc, lower(name)), '[]'::jsonb)
  into teams from stats;

  result := jsonb_build_object(
    'game', jsonb_build_object('code', g.code, 'title', g.title, 'stage', g.stage,
                               'number', g.q_index + 1, 'total', total,
                               'clock', g.deadline is not null, 'updated_at', g.updated_at),
    'remaining_ms', case when g.deadline is not null
                    then greatest(0, (extract(epoch from (g.deadline - now())) * 1000)::int) end,
    'points', jsonb_build_object('truth', pts_truth, 'fool', pts_fool),
    'role', case when is_host then 'host' when me.id is not null then 'team' end,
    'me', case when me.id is not null then jsonb_build_object('id', me.id, 'name', me.name, 'icon', me.icon) end,
    'teams', teams);

  if is_host then
    result := result || jsonb_build_object('questions',
      (select coalesce(jsonb_agg(jsonb_build_object('prompt', prompt, 'answer', answer) order by position), '[]'::jsonb)
       from public.fib_questions where game_id = g.id));
  end if;

  -- The fake that fooled the most teams, for the awards.
  if g.stage = 'done' then
    result := result || jsonb_build_object('best_fib', (
      select jsonb_build_object('text', a.body, 'team', t.name, 'icon', t.icon, 'votes', count(*))
      from public.fib_votes v
      join public.fib_questions fq on fq.id = v.question_id and fq.game_id = g.id and fq.position <= g.scored_upto
      join public.fib_answers a on a.id = v.choice and a.question_id = v.question_id
      join public.fib_teams t on t.id = a.team_id
      where v.team_id <> a.team_id
      group by a.id, a.body, t.name, t.icon
      order by count(*) desc, lower(a.body)
      limit 1));
  end if;

  if q.id is null then return result; end if;

  result := result || jsonb_build_object('question', jsonb_build_object('id', q.id, 'prompt', q.prompt));
  if me.id is not null then
    result := result || jsonb_build_object(
      'my_answer', (select body from public.fib_answers where question_id = q.id and team_id = me.id),
      'my_vote',   (select choice from public.fib_votes where question_id = q.id and team_id = me.id));
  end if;

  if g.stage = 'vote' then
    -- Same shuffled order and letters on every screen; a team never sees its own fake.
    select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'text', x.body, 'n', x.n) order by x.n), '[]'::jsonb)
    into choices
    from (select c.*, row_number() over (order by md5(c.id::text || q.id::text)) as n
          from (select a.id, a.body, a.team_id from public.fib_answers a where a.question_id = q.id
                union all select q.id, q.answer, null::uuid) c) x
    where me.id is null or x.team_id is distinct from me.id;
    result := result || jsonb_build_object('choices', choices);
  elsif g.stage = 'reveal' then
    -- Fakes first (least-fooling first, so it builds up), the real answer last.
    select coalesce(jsonb_agg(x.obj order by x.truth, x.votes, lower(x.body)), '[]'::jsonb)
    into choices
    from (
      select c.body, c.truth,
        (select count(*) from public.fib_votes v where v.question_id = q.id and v.choice = c.id) as votes,
        jsonb_build_object('id', c.id, 'text', c.body, 'truth', c.truth, 'author', c.author, 'icon', c.icon,
          'voters', (select coalesce(jsonb_agg(jsonb_build_object('name', t.name, 'icon', t.icon) order by lower(t.name)), '[]'::jsonb)
                     from public.fib_votes v join public.fib_teams t on t.id = v.team_id
                     where v.question_id = q.id and v.choice = c.id)) as obj
      from (select a.id, a.body, false as truth, t.name as author, t.icon
            from public.fib_answers a join public.fib_teams t on t.id = a.team_id
            where a.question_id = q.id
            union all select q.id, q.answer, true, null::text, null::text) c
    ) x;
    result := result || jsonb_build_object('reveal', choices);
  end if;

  return result;
end $$;

-- =====================================================================
-- Function privileges: only the public game functions are callable.
-- =====================================================================

revoke execute on function
  public.fib_norm(text), public.fib_icons(), public.fib_put_questions(uuid, jsonb),
  public.fib_tick(uuid), public.fib_start_clock(uuid), public.fib_game(text),
  public.fib_host_game(text, uuid), public.fib_team_turn(text, uuid, text),
  public.fib_create_game(text, jsonb), public.fib_set_questions(text, uuid, text, jsonb),
  public.fib_next(text, uuid), public.fib_end(text, uuid), public.fib_remove_team(text, uuid, uuid),
  public.fib_join(text, text, text), public.fib_rename(text, uuid, text, text), public.fib_answer(text, uuid, text), public.fib_vote(text, uuid, uuid),
  public.fib_state(text, uuid)
from public, anon, authenticated;

grant execute on function
  public.fib_create_game(text, jsonb), public.fib_set_questions(text, uuid, text, jsonb),
  public.fib_next(text, uuid), public.fib_end(text, uuid), public.fib_remove_team(text, uuid, uuid),
  public.fib_join(text, text, text), public.fib_rename(text, uuid, text, text), public.fib_answer(text, uuid, text), public.fib_vote(text, uuid, uuid),
  public.fib_state(text, uuid)
to anon, authenticated;
