-- The exchange and friends for everybody, also for learners who use one device and no sync.
--
-- The app makes an account when somebody joins one of the two, and copies nothing else into it.
-- What is new here: a person learns several languages, everybody who speaks one of them is found,
-- a code brings two friends together, and the week's points can come without the record.

-- Every language that a person learns, with the level. `learns` and `level` stay for older apps.
alter table aditok.exchange add column goals jsonb not null default '{}';
update aditok.exchange set goals = jsonb_build_object(learns, level);
drop index aditok.exchange_match;
create index exchange_by_time on aditok.exchange (active_at desc);

-- A code for one friend. It is kept as it is, because its owner may want to see it again.
create table aditok.welcome (
  code text primary key,
  account bigint not null references aditok.exchange on delete cascade,
  until timestamptz not null default now() + interval '7 days');
create index welcome_by_account on aditok.welcome (account);

-- The points of one week, from learners whose record is not here.
create table aditok.score (
  account bigint primary key references aditok.account on delete cascade,
  monday date not null, points int not null);

alter table aditok.welcome enable row level security;
alter table aditok.score enable row level security;

create or replace function aditok.shown(x aditok.exchange) returns jsonb
language sql stable set search_path = '' as $$
  select jsonb_build_object('id', x.account, 'name', x.name, 'speaks', to_jsonb(x.speaks),
    'goals', x.goals, 'learns', x.learns, 'level', x.level, 'topics', to_jsonb(x.topics)) $$;

-- `a` may ask `b`: `b` speaks something that `a` learns, and nothing stands between them.
create or replace function aditok.fits(a aditok.exchange, b aditok.exchange) returns boolean
language sql stable set search_path = '' as $$
  select a.account <> b.account and a.goals ?| b.speaks
    and not exists (select 1 from aditok.apart p where (p.one, p.other)
      in ((a.account, b.account), (b.account, a.account))) $$;

create or replace function aditok.week(account bigint) returns bigint
language sql stable set search_path = '' as $$
  select greatest((select coalesce(sum(points), 0) from (
      select least(sum(least(greatest((data ->> 'xp')::int, 0), 25)), 2000) as points
      from aditok.entry e where e.account = week.account and kind = 'log' and not gone
        and data ->> 'day' between to_char(date_trunc('week', now()), 'YYYY-MM-DD')
                               and to_char(now() + interval '1 day', 'YYYY-MM-DD')
      group by data ->> 'day') days),
    (select s.points from aditok.score s where s.account = week.account
      and s.monday = date_trunc('week', now())::date)) $$;

-- As before, and says whether the learner uses friends.
create or replace function public.exchange(token text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token);
begin
  if here is null then return jsonb_build_object('error', 'sync_unknown'); end if;
  update aditok.exchange set active_at = now()
    where account = here and active_at < now() - interval '1 hour';
  return jsonb_build_object('stopped', aditok.stopped(here),
    'friends', (select a.friend_code is not null from aditok.account a where a.id = here),
    'me', (select aditok.shown(x) from aditok.exchange x where account = here),
    'chats', coalesce((select jsonb_agg(aditok.shown(o) || jsonb_build_object(
        'state', case when p.accepted then 'partner' when p.asker = here then 'asked' else 'asks' end,
        'last', m.body, 'last_mine', m.sender = here, 'last_at', m.at,
        'unread', (select count(*) from aditok.message u where u.pair = p.id and u.sender <> here
          and u.id > case when p.asker = here then p.asker_read else p.asked_read end))
        order by coalesce(m.at, p.since) desc)
      from aditok.pair p
      join aditok.exchange o on o.account = case when p.asker = here then p.asked else p.asker end
      left join lateral (select * from aditok.message l where l.pair = p.id
        order by l.id desc limit 1) m on true
      where here in (p.asker, p.asked)), '[]'::jsonb));
end $$;

-- Comes in, or changes what others see. `learns` is the course that is open now.
create function public.exchange_join(token text, name text, speaks text[], goals jsonb, learns text,
  topics text[], adult boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token); known text[]; wanted text[]; main text;
begin
  if here is null then return jsonb_build_object('error', 'sync_unknown'); end if;
  if aditok.stopped(here) then return jsonb_build_object('error', 'exchange_stopped'); end if;
  if not coalesce(adult, false) then return jsonb_build_object('error', 'adults_only'); end if;
  if length(trim(coalesce(name, ''))) not between 1 and 40 then
    return jsonb_build_object('error', 'bad_name');
  end if;
  if jsonb_typeof(goals) is distinct from 'object' then
    return jsonb_build_object('error', 'bad_languages');
  end if;
  wanted := array(select jsonb_object_keys(exchange_join.goals) order by 1);
  known := array(select x from unnest(aditok.languages(speaks)) x where x <> all(wanted) order by 1);
  if cardinality(known) not between 1 and 6 or cardinality(wanted) = 0
    or cardinality(aditok.languages(wanted)) <> cardinality(wanted)
    or exists (select 1 from jsonb_each_text(exchange_join.goals) g where coalesce(g.value, '')
      not in ('Pre-A1', 'A1', 'A2', 'B1', 'B2', 'C1', 'C2'))
  then return jsonb_build_object('error', 'bad_languages'); end if;
  main := case when exchange_join.learns = any(wanted) then exchange_join.learns else wanted[1] end;
  insert into aditok.exchange as x (account, name, speaks, goals, learns, level, topics, adult_at)
  values (here, trim(exchange_join.name), known, exchange_join.goals, main,
    exchange_join.goals ->> main,
    -- Only words from the app's own list, so that nobody can write to strangers this way.
    (select coalesce(array_agg(t), '{}') from unnest(array['food', 'travel', 'music', 'films',
      'books', 'sport', 'work', 'study', 'family', 'nature', 'games', 'news']) t
      where t = any(exchange_join.topics)), now())
  on conflict (account) do update set name = excluded.name, speaks = excluded.speaks,
    goals = excluded.goals, learns = excluded.learns, level = excluded.level,
    topics = excluded.topics, active_at = now();
  return public.exchange(token);
end $$;

-- What apps before 0.17 call.
create or replace function public.exchange_on(token text, name text, speaks text[], learns text,
  level text, topics text[], adult boolean) returns jsonb
language sql security definer set search_path = '' as $$
  select public.exchange_join(token, name, speaks,
    jsonb_build_object(coalesce(learns, ''), coalesce(level, '')), learns, topics, adult) $$;

-- Who speaks a language that the learner learns: only `language`, or any of them. Those who also
-- learn one that the learner speaks come first.
create function public.exchange_find(token text, language text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token); me aditok.exchange;
begin
  if here is null then return jsonb_build_object('error', 'sync_unknown'); end if;
  if aditok.stopped(here) then return jsonb_build_object('error', 'exchange_stopped'); end if;
  if not aditok.may('find', here::text, 120) then
    return jsonb_build_object('error', 'too_many_tries');
  end if;
  select * into me from aditok.exchange where account = here;
  if not found then return jsonb_build_object('error', 'exchange_off'); end if;
  return jsonb_build_object('people', coalesce((select jsonb_agg(
      aditok.shown(x) || jsonb_build_object('mutual', x.goals ?| me.speaks)
      order by x.goals ?| me.speaks desc,
        cardinality(array(select unnest(x.topics) intersect select unnest(me.topics))) desc,
        x.active_at desc)
    from (select x.* from aditok.exchange x
      where x.active_at > now() - interval '60 days' and aditok.fits(me, x)
        and (exchange_find.language is null or exchange_find.language = any(x.speaks))
        and not aditok.stopped(x.account)
        and not exists (select 1 from aditok.pair p
          where (p.asker, p.asked) in ((here, x.account), (x.account, here)))
      order by x.goals ?| me.speaks desc, x.active_at desc limit 40) x), '[]'::jsonb));
end $$;

create or replace function public.exchange_find(token text) returns jsonb
language sql security definer set search_path = '' as $$
  select public.exchange_find(token, null) $$;

-- The learner's open codes, after making one or taking one back.
create function public.exchange_invites(token text, make boolean, cancel text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token);
begin
  if here is null then return jsonb_build_object('error', 'sync_unknown'); end if;
  if aditok.stopped(here) then return jsonb_build_object('error', 'exchange_stopped'); end if;
  if not exists (select 1 from aditok.exchange where account = here) then
    return jsonb_build_object('error', 'exchange_off');
  end if;
  delete from aditok.welcome where account = here and (until < now() or code = cancel);
  if make then
    if not aditok.may('welcome', here::text, 20)
      or (select count(*) from aditok.welcome where account = here) >= 10 then
      return jsonb_build_object('error', 'too_many_invites');
    end if;
    insert into aditok.welcome (code, account) values (aditok.code(8), here);
  end if;
  return jsonb_build_object('invites', coalesce((select jsonb_agg(
      jsonb_build_object('code', code, 'until', until) order by until desc)
    from aditok.welcome where account = here), '[]'::jsonb));
end $$;

-- Uses a friend's code. Making it was one yes and using it is the other, so the chat is open.
create function public.exchange_enter(token text, code text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token); them bigint;
begin
  if here is null then return jsonb_build_object('error', 'sync_unknown'); end if;
  if aditok.stopped(here) then return jsonb_build_object('error', 'exchange_stopped'); end if;
  if not aditok.may('enter', here::text, 20) or not aditok.may('enter', aditok.address(), 40) then
    return jsonb_build_object('error', 'too_many_tries');
  end if;
  if not exists (select 1 from aditok.exchange where account = here) then
    return jsonb_build_object('error', 'exchange_off');
  end if;
  select w.account into them from aditok.welcome w
    where w.code = aditok.plain(exchange_enter.code) and w.until > now() for update;
  if them is null or aditok.stopped(them) then
    return jsonb_build_object('error', 'wrong_code');
  end if;
  if them = here then return jsonb_build_object('error', 'own_code'); end if;
  if exists (select 1 from aditok.apart p
      where (p.one, p.other) in ((here, them), (them, here))) then
    return jsonb_build_object('error', 'partner_gone');
  end if;
  delete from aditok.welcome w where w.code = aditok.plain(exchange_enter.code);
  insert into aditok.pair (asker, asked, accepted) values (them, here, true)
    on conflict (least(asker, asked), greatest(asker, asked)) do update set accepted = true;
  return public.exchange(token) || jsonb_build_object('met', them);
end $$;

-- This week's points of a learner who uses friends without sync, and then the friends.
create function public.friends_score(token text, monday date, points int) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token);
begin
  if here is null then return jsonb_build_object('error', 'sync_unknown'); end if;
  insert into aditok.score as s (account, monday, points)
  select here, friends_score.monday, least(greatest(friends_score.points, 0), 14000)
  from aditok.account a where a.id = here and a.friend_code is not null
    and friends_score.monday between current_date - 8 and current_date + 1
  on conflict (account) do update set monday = excluded.monday, points = excluded.points;
  return public.friends(token);
end $$;

-- As before, and the points go too.
create or replace function public.friends_off(token text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token);
begin
  update aditok.account set friend_code = null where id = here;
  delete from aditok.friendship where here in (asker, asked);
  delete from aditok.score where account = here;
  return public.friends(token);
end $$;

-- A device that joined another account leaves the one it had. That one goes with it, unless it is
-- the same or other devices use it.
create function public.sync_replace(token text, old text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token); left_behind bigint := aditok.owner(old);
begin
  if here is null then return jsonb_build_object('error', 'sync_unknown'); end if;
  if token = old then return '{}'::jsonb; end if;
  delete from aditok.device d where d.token = aditok.print(sync_replace.old);
  delete from aditok.account a where a.id = left_behind and a.id <> here
    and not exists (select 1 from aditok.device d where d.account = a.id);
  return '{}'::jsonb;
end $$;

create or replace function public.awake() returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  delete from aditok.call where at < now() - interval '1 day';
  delete from aditok.welcome where until < now();
  delete from aditok.score where monday < current_date - 8;
  delete from aditok.recording where at < now() - interval '30 days';
  delete from aditok.message where at < now() - interval '90 days';
  delete from aditok.report where decided_at < now() - interval '180 days';
  return true;
end $$;

revoke all on all functions in schema aditok from public;
do $$
declare f regprocedure;
begin
  for f in select p.oid from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in
    ('exchange_join', 'exchange_find', 'exchange_invites', 'exchange_enter', 'friends_score',
     'sync_replace')
  loop
    execute format('revoke all on function %s from public', f);
    execute format('grant execute on function %s to anon', f);
  end loop;
end $$;
