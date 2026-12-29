-- The language exchange: two learners who speak each other's target language write to each other.
--
-- It is off until the learner says that they are an adult and chooses what others see. Nobody can
-- write to a stranger: one asks, and only after the other said yes can both write. Blocking,
-- declining and reporting end a chat for good, for both.

alter table aditok.account add column barred boolean not null default false;

create table aditok.exchange (
  account bigint primary key references aditok.account on delete cascade,
  name text not null check (length(name) between 1 and 40),
  speaks text[] not null check (cardinality(speaks) between 1 and 6),
  learns text not null, level text not null, topics text[] not null default '{}',
  adult_at timestamptz not null, -- when they said that they are 18 or older
  since timestamptz not null default now(), active_at timestamptz not null default now());
create index exchange_match on aditok.exchange (learns, active_at desc);

create table aditok.pair (
  id bigint generated always as identity primary key,
  asker bigint not null references aditok.exchange on delete cascade,
  asked bigint not null references aditok.exchange on delete cascade,
  accepted boolean not null default false, since timestamptz not null default now(),
  asker_read bigint not null default 0, asked_read bigint not null default 0,
  check (asker <> asked));
create unique index pair_once on aditok.pair (least(asker, asked), greatest(asker, asked));
create index pair_by_asker on aditok.pair (asker);
create index pair_by_asked on aditok.pair (asked);

create table aditok.message (
  id bigint generated always as identity primary key,
  pair bigint not null references aditok.pair on delete cascade,
  sender bigint not null references aditok.exchange on delete cascade,
  key uuid not null unique, -- chosen by the app, so that sending again does not write twice
  body text not null check (length(body) between 1 and 1000),
  at timestamptz not null default now());
create index message_in_order on aditok.message (pair, id);
create index message_by_sender on aditok.message (sender);

-- These two never see each other again.
create table aditok.apart (
  one bigint not null references aditok.account on delete cascade,
  other bigint not null references aditok.account on delete cascade,
  since timestamptz not null default now(), primary key (one, other));
create index apart_by_other on aditok.apart (other);

-- A report keeps its own copy of the last messages, because the chat ends with it.
create table aditok.report (
  id bigint generated always as identity primary key,
  about bigint references aditok.account on delete set null,
  by bigint references aditok.account on delete set null,
  about_name text not null, reason text not null, note text not null default '',
  messages jsonb not null default '[]', at timestamptz not null default now(),
  decided_at timestamptz, barred boolean);
create index report_by_about on aditok.report (about);
create index report_by_by on aditok.report (by);

alter table aditok.exchange enable row level security;
alter table aditok.pair enable row level security;
alter table aditok.message enable row level security;
alter table aditok.apart enable row level security;
alter table aditok.report enable row level security;

-- For whoever reads the reports: `select * from aditok.open_reports`, and then
-- `select aditok.decide(1, true)` to keep the person of report 1 out, or false to let them go on.
create view aditok.open_reports with (security_invoker = true) as
  select r.id, r.at, r.about_name as person, r.reason, r.note,
    (select string_agg(m ->> 'who' || ': ' || (m ->> 'text'), E'\n' order by n)
     from jsonb_array_elements(r.messages) with ordinality as x(m, n)) as messages,
    (select count(*) from aditok.report o where o.about = r.about) as reports_about_them
  from aditok.report r where r.decided_at is null order by r.at;

create function aditok.decide(report bigint, bar boolean) returns text
language plpgsql set search_path = '' as $$
declare them bigint;
begin
  update aditok.report r set decided_at = now(), barred = bar where r.id = report
  returning about into them;
  if not found then return 'There is no such report.'; end if;
  if bar then
    update aditok.account set barred = true where id = them;
    delete from aditok.exchange where account = them;
    update aditok.report set decided_at = now(), barred = true
      where about = them and decided_at is null;
    return 'This person is out of the exchange.';
  end if;
  return 'Closed. This person can go on.';
end $$;

-- Until somebody has read the reports, three from different people are enough to stop a person.
create function aditok.stopped(account bigint) returns boolean
language sql stable set search_path = '' as $$
  select (select barred from aditok.account a where a.id = stopped.account)
    or (select count(distinct by) from aditok.report r
        where r.about = stopped.account and decided_at is null) >= 3 $$;

create function aditok.languages(given text[]) returns text[]
language sql immutable set search_path = '' as $$
  select coalesce(array_agg(distinct x), '{}') from unnest(given) x
  where x in ('de', 'fr', 'es', 'cs', 'it', 'pt', 'nl', 'ja', 'ko', 'zh', 'ar', 'ru', 'tr', 'hi',
    'sw', 'en') $$;

-- What another learner sees of a person.
create function aditok.shown(x aditok.exchange) returns jsonb
language sql stable set search_path = '' as $$
  select jsonb_build_object('id', x.account, 'name', x.name, 'speaks', to_jsonb(x.speaks),
    'learns', x.learns, 'level', x.level, 'topics', to_jsonb(x.topics)) $$;

-- The two may meet: each speaks what the other learns, and nothing stands between them.
create function aditok.fits(a aditok.exchange, b aditok.exchange) returns boolean
language sql stable set search_path = '' as $$
  select a.account <> b.account and a.learns = any(b.speaks) and b.learns = any(a.speaks)
    and not exists (select 1 from aditok.apart p where (p.one, p.other)
      in ((a.account, b.account), (b.account, a.account))) $$;

-- Ends what is between two people, for good.
create function aditok.part(here bigint, other bigint) returns void
language sql set search_path = '' as $$
  delete from aditok.pair
    where (asker = here and asked = other) or (asker = other and asked = here);
  insert into aditok.apart (one, other) select here, a.id from aditok.account a
    where a.id = part.other and a.id <> here on conflict do nothing $$;

create function public.exchange(token text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token);
begin
  if here is null then return jsonb_build_object('error', 'sync_unknown'); end if;
  update aditok.exchange set active_at = now()
    where account = here and active_at < now() - interval '1 hour';
  return jsonb_build_object('stopped', aditok.stopped(here),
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

create function public.exchange_on(token text, name text, speaks text[], learns text, level text,
  topics text[], adult boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token); known text[] := aditok.languages(speaks);
begin
  if here is null then return jsonb_build_object('error', 'sync_unknown'); end if;
  if aditok.stopped(here) then return jsonb_build_object('error', 'exchange_stopped'); end if;
  if not coalesce(adult, false) then return jsonb_build_object('error', 'adults_only'); end if;
  if length(trim(coalesce(name, ''))) not between 1 and 40 then
    return jsonb_build_object('error', 'bad_name');
  end if;
  known := array_remove(known, learns);
  if cardinality(known) not between 1 and 6 or cardinality(aditok.languages(array[learns])) = 0
    or coalesce(level, '') not in ('Pre-A1', 'A1', 'A2', 'B1', 'B2', 'C1', 'C2')
  then return jsonb_build_object('error', 'bad_languages'); end if;
  insert into aditok.exchange as x (account, name, speaks, learns, level, topics, adult_at)
  values (here, trim(exchange_on.name), known, exchange_on.learns, exchange_on.level,
    -- Only words from the app's own list, so that nobody can write to strangers this way.
    (select coalesce(array_agg(t), '{}') from unnest(array['food', 'travel', 'music', 'films',
      'books', 'sport', 'work', 'study', 'family', 'nature', 'games', 'news']) t
      where t = any(exchange_on.topics)), now())
  on conflict (account) do update set name = excluded.name, speaks = excluded.speaks,
    learns = excluded.learns, level = excluded.level, topics = excluded.topics, active_at = now();
  return public.exchange(token);
end $$;

-- Takes the learner out, with all chats and messages.
create function public.exchange_off(token text) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  delete from aditok.exchange where account = aditok.owner(token);
  return public.exchange(token);
end $$;

create function public.exchange_find(token text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token); me aditok.exchange;
begin
  if here is null then return jsonb_build_object('error', 'sync_unknown'); end if;
  if aditok.stopped(here) then return jsonb_build_object('error', 'exchange_stopped'); end if;
  if not aditok.may('find', here::text, 60) then
    return jsonb_build_object('error', 'too_many_tries');
  end if;
  select * into me from aditok.exchange where account = here;
  if not found then return jsonb_build_object('error', 'exchange_off'); end if;
  return jsonb_build_object('people', coalesce((select jsonb_agg(aditok.shown(x)
      order by cardinality(array(select unnest(x.topics) intersect select unnest(me.topics))) desc,
        x.active_at desc)
    from (select x.* from aditok.exchange x
      where x.learns = any(me.speaks) and x.active_at > now() - interval '60 days'
        and aditok.fits(me, x) and not aditok.stopped(x.account)
        and not exists (select 1 from aditok.pair p
          where (p.asker, p.asked) in ((here, x.account), (x.account, here)))
      order by x.active_at desc limit 20) x), '[]'::jsonb));
end $$;

create function public.exchange_ask(token text, id bigint) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token); me aditok.exchange; them aditok.exchange;
begin
  if here is null then return jsonb_build_object('error', 'sync_unknown'); end if;
  if aditok.stopped(here) then return jsonb_build_object('error', 'exchange_stopped'); end if;
  if not aditok.may('ask', here::text, 10) then
    return jsonb_build_object('error', 'too_many_tries');
  end if;
  select * into me from aditok.exchange x where x.account = here;
  if not found then return jsonb_build_object('error', 'exchange_off'); end if;
  select * into them from aditok.exchange x where x.account = exchange_ask.id;
  if not found or not aditok.fits(me, them) or aditok.stopped(them.account) then
    return jsonb_build_object('error', 'partner_gone');
  end if;
  -- Whoever asks somebody who already asked says yes.
  update aditok.pair set accepted = true where asker = them.account and asked = here;
  if not found then
    if (select count(*) from aditok.pair where asker = here and not accepted) >= 10 then
      return jsonb_build_object('error', 'too_many_asked');
    end if;
    insert into aditok.pair (asker, asked) values (here, them.account) on conflict do nothing;
  end if;
  return public.exchange(token);
end $$;

-- Yes to somebody who asked, or an end: to a question, to a chat, or to one's own question.
create function public.exchange_answer(token text, id bigint, yes boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token);
begin
  if here is null then return jsonb_build_object('error', 'sync_unknown'); end if;
  if yes then
    if aditok.stopped(here) then return jsonb_build_object('error', 'exchange_stopped'); end if;
    update aditok.pair set accepted = true where asker = exchange_answer.id and asked = here;
    if not found then return jsonb_build_object('error', 'partner_gone'); end if;
  else
    -- Taking back one's own question leaves both free to meet later.
    delete from aditok.pair where asker = here and asked = exchange_answer.id and not accepted;
    if not found then perform aditok.part(here, exchange_answer.id); end if;
  end if;
  return public.exchange(token);
end $$;

-- The messages after `after`, or the last hundred. Reading them marks them as read.
create function public.exchange_read(token text, id bigint, after bigint) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token); chat aditok.pair; news jsonb; newest bigint;
begin
  if here is null then return jsonb_build_object('error', 'sync_unknown'); end if;
  select * into chat from aditok.pair p where p.accepted
    and (p.asker, p.asked) in ((here, exchange_read.id), (exchange_read.id, here));
  if not found then return jsonb_build_object('error', 'partner_gone'); end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'mine', m.sender = here,
      'text', m.body, 'at', m.at) order by m.id), '[]'), max(m.id) into news, newest
  from (select * from aditok.message m where m.pair = chat.id and m.id > exchange_read.after
        order by m.id desc limit 100) m;
  if newest is not null then
    update aditok.pair p set asker_read = case when asker = here then newest else asker_read end,
      asked_read = case when asked = here then newest else asked_read end where p.id = chat.id;
  end if;
  return jsonb_build_object('messages', news);
end $$;

create function public.exchange_send(token text, id bigint, key uuid, body text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token); chat bigint;
begin
  if here is null then return jsonb_build_object('error', 'sync_unknown'); end if;
  if aditok.stopped(here) then return jsonb_build_object('error', 'exchange_stopped'); end if;
  if length(trim(coalesce(body, ''))) not between 1 and 1000 then
    return jsonb_build_object('error', 'message_too_long');
  end if;
  if not aditok.may('send', here::text, 200) then
    return jsonb_build_object('error', 'too_many_tries');
  end if;
  if aditok.full() then return jsonb_build_object('error', 'sync_full'); end if;
  select p.id into chat from aditok.pair p where p.accepted
    and (p.asker, p.asked) in ((here, exchange_send.id), (exchange_send.id, here));
  if chat is null then return jsonb_build_object('error', 'partner_gone'); end if;
  insert into aditok.message (pair, sender, key, body)
  values (chat, here, exchange_send.key, trim(exchange_send.body)) on conflict do nothing;
  return '{}'::jsonb;
end $$;

-- Tells whoever runs Aditok about a person, and ends the chat with them.
create function public.exchange_report(token text, id bigint, reason text, note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token); them aditok.exchange; chat bigint;
begin
  if here is null then return jsonb_build_object('error', 'sync_unknown'); end if;
  if not aditok.may('report', here::text, 20) then
    return jsonb_build_object('error', 'too_many_tries');
  end if;
  select * into them from aditok.exchange x where x.account = exchange_report.id;
  if not found or not exists (select 1 from aditok.exchange where account = here)
    or them.account = here then
    return jsonb_build_object('error', 'partner_gone');
  end if;
  select p.id into chat from aditok.pair p
    where (p.asker, p.asked) in ((here, them.account), (them.account, here));
  insert into aditok.report (about, by, about_name, reason, note, messages)
  values (them.account, here, them.name,
    case when reason in ('sexual', 'insults', 'money', 'minor', 'other') then reason else 'other' end,
    left(coalesce(note, ''), 1000),
    (select coalesce(jsonb_agg(jsonb_build_object('at', m.at, 'text', m.body,
       'who', case when m.sender = here then 'reporter' else 'reported' end) order by m.id), '[]')
     from (select * from aditok.message m where m.pair = chat order by m.id desc limit 50) m));
  perform aditok.part(here, them.account);
  return public.exchange(token);
end $$;

-- The daily check also deletes what is too old to keep.
create or replace function public.awake() returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  delete from aditok.message where at < now() - interval '90 days';
  delete from aditok.report where decided_at < now() - interval '180 days';
  return true;
end $$;

revoke all on all functions in schema aditok from public;
do $$
declare f regprocedure;
begin
  for f in select p.oid from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in
    ('exchange', 'exchange_on', 'exchange_off', 'exchange_find', 'exchange_ask', 'exchange_answer',
     'exchange_read', 'exchange_send', 'exchange_report')
  loop
    execute format('revoke all on function %s from public', f);
    execute format('grant execute on function %s to anon', f);
  end loop;
end $$;
