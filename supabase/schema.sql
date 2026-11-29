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
-- =====================================================================

drop table if exists public.fib_votes, public.fib_answers, public.fib_teams,
                     public.fib_questions, public.fib_games cascade;

create table public.fib_games (
  id          uuid primary key default gen_random_uuid(),
  code        text not null unique,
  host_key    uuid not null default gen_random_uuid(),
  title       text not null default '' check (char_length(title) <= 80),
  stage       text not null default 'lobby' check (stage in ('lobby', 'write', 'vote', 'reveal', 'done')),
  q_index     int  not null default 0,     -- current question (0-based position)
  scored_upto int  not null default -1,    -- questions at or before this position count toward scores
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
  team_key  uuid not null default gen_random_uuid(),
  joined_at timestamptz not null default now()
);
create unique index fib_teams_name_uidx on public.fib_teams (game_id, lower(trim(name)));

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

create or replace function public.fib_game(p_code text) returns public.fib_games
language sql stable security definer set search_path = public as $$
  select * from public.fib_games where code = upper(trim(p_code));
$$;

create or replace function public.fib_host_game(p_code text, p_key uuid) returns public.fib_games
language plpgsql stable security definer set search_path = public as $$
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

-- Move the game on: lobby → write → vote → reveal → next question's write … → done.
create or replace function public.fib_next(p_code text, p_key uuid)
returns void language plpgsql security definer set search_path = public as $$
declare g public.fib_games; total int;
begin
  g := public.fib_host_game(p_code, p_key);
  select count(*) into total from public.fib_questions where game_id = g.id;
  if g.stage = 'lobby' then
    if total = 0 then raise exception 'Add some questions first'; end if;
    if (select count(*) from public.fib_teams where game_id = g.id) < 2 then raise exception 'Wait for at least 2 teams to join'; end if;
    update public.fib_games set stage = 'write', q_index = 0 where id = g.id;
  elsif g.stage = 'write' then
    update public.fib_games set stage = 'vote' where id = g.id;
  elsif g.stage = 'vote' then
    update public.fib_games set stage = 'reveal', scored_upto = g.q_index where id = g.id;
  elsif g.stage = 'reveal' then
    if g.q_index + 1 < total then
      update public.fib_games set stage = 'write', q_index = g.q_index + 1 where id = g.id;
    else
      update public.fib_games set stage = 'done' where id = g.id;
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
  update public.fib_games set stage = 'done', updated_at = now() where id = g.id;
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

create or replace function public.fib_join(p_code text, p_name text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare g public.fib_games; t public.fib_teams; n text := trim(coalesce(p_name, ''));
begin
  g := public.fib_game(p_code);
  if g.id is null then raise exception 'No game with that code'; end if;
  if g.stage = 'done' then raise exception 'This game has ended'; end if;
  if n = '' or char_length(n) > 30 then raise exception 'Team name must be 1 to 30 characters'; end if;
  if (select count(*) from public.fib_teams where game_id = g.id) >= 40 then raise exception 'This game is full'; end if;
  begin
    insert into public.fib_teams (game_id, name) values (g.id, n) returning * into t;
  exception when unique_violation then
    raise exception 'That team name is taken. Pick another.';
  end;
  update public.fib_games set updated_at = now() where id = g.id;
  return jsonb_build_object('team_id', t.id, 'team_key', t.team_key, 'name', t.name);
end $$;

-- Private: the team for a key, plus the current question while answers or votes are open.
create or replace function public.fib_team_turn(p_code text, p_key uuid, p_stage text,
  out g public.fib_games, out me public.fib_teams, out q public.fib_questions)
language plpgsql stable security definer set search_path = public as $$
begin
  g := public.fib_game(p_code);
  if g.id is null then raise exception 'Game not found'; end if;
  select * into me from public.fib_teams where game_id = g.id and team_key = p_key;
  if me.id is null then raise exception 'Your team is no longer in this game. Join again.'; end if;
  if g.stage <> p_stage then
    raise exception '%', case p_stage when 'write' then 'Answers are closed for this question' else 'Voting is closed for this question' end;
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
  update public.fib_games set updated_at = now() where id = (r.g).id;
end $$;

-- =====================================================================
-- Game state for one screen. p_key is a team key, the host key, or null.
-- Points: +2 for voting for the real answer, +1 to a team for every
-- other team that votes for its fake.
-- =====================================================================

create or replace function public.fib_state(p_code text, p_key uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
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

  with scored as (
    select id from public.fib_questions where game_id = g.id and position <= g.scored_upto
  ), pts as (
    select v.team_id, v.question_id, 2 as p
    from public.fib_votes v join scored s on s.id = v.question_id
    where v.choice = v.question_id
    union all
    select a.team_id, v.question_id, 1
    from public.fib_votes v join scored s on s.id = v.question_id
    join public.fib_answers a on a.id = v.choice and a.question_id = v.question_id
    where a.team_id <> v.team_id
  ), totals as (
    select t.id, t.name,
      coalesce((select sum(p) from pts where pts.team_id = t.id), 0) as score,
      coalesce((select sum(p) from pts where pts.team_id = t.id and pts.question_id = q.id and g.stage = 'reveal'), 0) as gained,
      case g.stage
        when 'write' then exists (select 1 from public.fib_answers a where a.question_id = q.id and a.team_id = t.id)
        when 'vote'  then exists (select 1 from public.fib_votes v where v.question_id = q.id and v.team_id = t.id)
        else false end as done
    from public.fib_teams t where t.game_id = g.id
  )
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'score', score, 'gained', gained, 'done', done)
                            order by score desc, lower(name)), '[]'::jsonb)
  into teams from totals;

  result := jsonb_build_object(
    'game', jsonb_build_object('code', g.code, 'title', g.title, 'stage', g.stage,
                               'number', g.q_index + 1, 'total', total, 'updated_at', g.updated_at),
    'role', case when is_host then 'host' when me.id is not null then 'team' end,
    'me', case when me.id is not null then jsonb_build_object('id', me.id, 'name', me.name) end,
    'teams', teams);

  if is_host then
    result := result || jsonb_build_object('questions',
      (select coalesce(jsonb_agg(jsonb_build_object('prompt', prompt, 'answer', answer) order by position), '[]'::jsonb)
       from public.fib_questions where game_id = g.id));
  end if;

  if q.id is null then return result; end if;

  result := result || jsonb_build_object('question', jsonb_build_object('id', q.id, 'prompt', q.prompt));
  if me.id is not null then
    result := result || jsonb_build_object(
      'my_answer', (select body from public.fib_answers where question_id = q.id and team_id = me.id),
      'my_vote',   (select choice from public.fib_votes where question_id = q.id and team_id = me.id));
  end if;

  if is_host and g.stage in ('write', 'vote') then
    result := result || jsonb_build_object('truth', q.answer, 'answers',
      (select coalesce(jsonb_agg(jsonb_build_object('team', t.name, 'text', a.body,
                         'votes', (select count(*) from public.fib_votes v where v.question_id = q.id and v.choice = a.id))
                       order by lower(t.name)), '[]'::jsonb)
       from public.fib_answers a join public.fib_teams t on t.id = a.team_id where a.question_id = q.id),
      'truth_votes', (select count(*) from public.fib_votes v where v.question_id = q.id and v.choice = q.id));
  end if;

  if g.stage = 'vote' then
    -- Same shuffled order on every screen; a team never sees its own fake.
    select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'text', c.body) order by md5(c.id::text || q.id::text)), '[]'::jsonb)
    into choices
    from (select a.id, a.body from public.fib_answers a
          where a.question_id = q.id and (me.id is null or a.team_id <> me.id)
          union all select q.id, q.answer) c;
    result := result || jsonb_build_object('choices', choices);
  elsif g.stage = 'reveal' then
    -- Fakes first (most-fooled first), the real answer last.
    select coalesce(jsonb_agg(x.obj order by x.truth, x.votes desc, lower(x.body)), '[]'::jsonb)
    into choices
    from (
      select c.body, c.truth,
        (select count(*) from public.fib_votes v where v.question_id = q.id and v.choice = c.id) as votes,
        jsonb_build_object('id', c.id, 'text', c.body, 'truth', c.truth, 'author', c.author,
          'voters', (select coalesce(jsonb_agg(t.name order by lower(t.name)), '[]'::jsonb)
                     from public.fib_votes v join public.fib_teams t on t.id = v.team_id
                     where v.question_id = q.id and v.choice = c.id)) as obj
      from (select a.id, a.body, false as truth, t.name as author
            from public.fib_answers a join public.fib_teams t on t.id = a.team_id
            where a.question_id = q.id
            union all select q.id, q.answer, true, null::text) c
    ) x;
    result := result || jsonb_build_object('reveal', choices);
  end if;

  return result;
end $$;

-- =====================================================================
-- Function privileges: only the public game functions are callable.
-- =====================================================================

revoke execute on function
  public.fib_norm(text), public.fib_put_questions(uuid, jsonb), public.fib_game(text),
  public.fib_host_game(text, uuid), public.fib_team_turn(text, uuid, text),
  public.fib_create_game(text, jsonb), public.fib_set_questions(text, uuid, text, jsonb),
  public.fib_next(text, uuid), public.fib_end(text, uuid), public.fib_remove_team(text, uuid, uuid),
  public.fib_join(text, text), public.fib_answer(text, uuid, text), public.fib_vote(text, uuid, uuid),
  public.fib_state(text, uuid)
from public, anon, authenticated;

grant execute on function
  public.fib_create_game(text, jsonb), public.fib_set_questions(text, uuid, text, jsonb),
  public.fib_next(text, uuid), public.fib_end(text, uuid), public.fib_remove_team(text, uuid, uuid),
  public.fib_join(text, text), public.fib_answer(text, uuid, text), public.fib_vote(text, uuid, uuid),
  public.fib_state(text, uuid)
to anon, authenticated;
