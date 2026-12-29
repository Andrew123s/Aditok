-- Sync, friends and scores, on Supabase.
--
-- Nothing here is reachable but the functions at the end. The app calls them over Supabase's REST
-- address. A device proves who it is with a token that only it has: there is no e-mail address and
-- no password. The database keeps fingerprints of tokens and codes, never the codes themselves,
-- except the friend code, which is meant to be passed on.

create schema aditok;
revoke all on schema aditok from public;

create table aditok.account (
  id bigint generated always as identity primary key,
  name text not null check (length(name) between 1 and 40),
  recovery bytea not null unique,
  friend_code text unique,
  last bigint not null default 0, -- the number of the newest entry
  bytes bigint not null default 0,
  created_at timestamptz not null default now(),
  seen_at timestamptz not null default now());

create table aditok.device (
  token bytea primary key,
  account bigint not null references aditok.account on delete cascade,
  created_at timestamptz not null default now());
create index device_by_account on aditok.device (account);

create table aditok.invite (
  code bytea primary key,
  account bigint not null references aditok.account on delete cascade,
  until timestamptz not null);
create index invite_by_account on aditok.invite (account);

-- One row of a learner's record. `at` is when it changed on the device, `seq` its place in the
-- order in which the other devices fetch it. A removed row stays, as gone.
create table aditok.entry (
  account bigint not null references aditok.account on delete cascade,
  kind text not null, key text not null,
  data jsonb not null, gone boolean not null, at timestamptz not null, seq bigint not null,
  primary key (account, kind, key));
create index entry_in_order on aditok.entry (account, seq);
create index entry_score on aditok.entry (account, (data ->> 'day')) where kind = 'log';

create table aditok.friendship (
  asker bigint not null references aditok.account on delete cascade,
  asked bigint not null references aditok.account on delete cascade,
  accepted boolean not null default false,
  since timestamptz not null default now(),
  primary key (asker, asked), check (asker <> asked));
create index friendship_by_asked on aditok.friendship (asked);

-- How often something was tried in this hour. `who` is a fingerprint and is gone after a day.
create table aditok.tries (
  what text not null, who bytea not null, hour timestamptz not null, n int not null,
  primary key (what, who, hour));

-- A second lock, should the schema ever be opened by mistake: without policies nobody reads.
alter table aditok.account enable row level security;
alter table aditok.device enable row level security;
alter table aditok.invite enable row level security;
alter table aditok.entry enable row level security;
alter table aditok.friendship enable row level security;
alter table aditok.tries enable row level security;

create function aditok.print(secret text) returns bytea
language sql immutable set search_path = '' as $$ select sha256(convert_to(secret, 'UTF8')) $$;

-- Letters and digits that nobody confuses. 32 of them, so every byte is fair.
create function aditok.code(size int) returns text
language sql volatile set search_path = '' as $$
  select string_agg(substr('ABCDEFGHJKLMNPQRSTUVWXYZ23456789', get_byte(b, i) % 32 + 1, 1), '')
  from (select uuid_send(gen_random_uuid()) as b) x, unnest('{0,1,2,3,4,5,7,9,10,11,12,13}'::int[])
    with ordinality as p(i, n) where n <= size $$;

create function aditok.plain(code text) returns text
language sql immutable set search_path = '' as $$
  select upper(regexp_replace(coalesce(code, ''), '[^A-Za-z0-9]', '', 'g')) $$;

-- True while this is not tried too often.
create function aditok.may(what text, who text, most int) returns boolean
language plpgsql set search_path = '' as $$
declare tried int;
begin
  insert into aditok.tries values (what, aditok.print(who), date_trunc('hour', now()), 1)
  on conflict on constraint tries_pkey do update set n = tries.n + 1 returning n into tried;
  if tried = 1 then delete from aditok.tries where hour < now() - interval '1 day'; end if;
  return tried <= most;
end $$;

-- Cloudflare, in front of Supabase, sets the first one itself; a caller can write into the second.
create function aditok.address() returns text
language sql stable set search_path = '' as $$
  select coalesce(h ->> 'cf-connecting-ip', split_part(h ->> 'x-forwarded-for', ',', 1), '')
  from (select nullif(current_setting('request.headers', true), '')::json as h) x $$;

-- The free plan stops taking anything at 500 MB, so new entries stop earlier.
create function aditok.full() returns boolean
language sql volatile set search_path = '' as $$
  select pg_database_size(current_database()) > 450000000 $$;

create function aditok.owner(token text) returns bigint
language sql stable set search_path = '' as $$
  select account from aditok.device d where d.token = aditok.print(owner.token) $$;

create function aditok.new_device(account bigint) returns text
language plpgsql set search_path = '' as $$
declare token text := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
begin
  insert into aditok.device (token, account) values (aditok.print(token), account);
  -- The oldest devices go when there are more than ten.
  delete from aditok.device d where d.account = new_device.account and d.token not in
    (select x.token from aditok.device x where x.account = new_device.account
     order by x.created_at desc limit 10);
  return token;
end $$;

create function aditok.week(account bigint) returns bigint
language sql stable set search_path = '' as $$
  select coalesce(sum(points), 0) from (
    select least(sum(least(greatest((data ->> 'xp')::int, 0), 25)), 2000) as points
    from aditok.entry e where e.account = week.account and kind = 'log' and not gone
      and data ->> 'day' between to_char(date_trunc('week', now()), 'YYYY-MM-DD')
                             and to_char(now() + interval '1 day', 'YYYY-MM-DD')
    group by data ->> 'day') days $$;

-- What the app calls. A problem is an answer with `error`, so that tries still count.

create function public.sync_start(name text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare recovery text := aditok.code(10) || aditok.code(10); made bigint;
begin
  if not aditok.may('start', aditok.address(), 10) or not aditok.may('start', 'everyone', 200) then
    return jsonb_build_object('error', 'too_many_tries');
  end if;
  if aditok.full() then return jsonb_build_object('error', 'sync_full'); end if;
  insert into aditok.account (name, recovery)
  values (left(coalesce(nullif(trim(sync_start.name), ''), '?'), 40), aditok.print(recovery))
  returning id into made;
  return jsonb_build_object('token', aditok.new_device(made), 'recovery', recovery);
end $$;

-- A code for one more device. It works once and for ten minutes.
create function public.sync_invite(token text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token); fresh text := aditok.code(8);
begin
  if here is null then return jsonb_build_object('error', 'sync_unknown'); end if;
  delete from aditok.invite where account = here or until < now();
  insert into aditok.invite values (aditok.print(fresh), here, now() + interval '10 minutes');
  return jsonb_build_object('code', fresh, 'minutes', 10);
end $$;

-- Joins with the short code from another device, or with the long recovery code.
create function public.sync_join(code text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare given bytea := aditok.print(aditok.plain(code)); found bigint;
begin
  if not aditok.may('join', aditok.address(), 20) or not aditok.may('join', 'everyone', 2000) then
    return jsonb_build_object('error', 'too_many_tries');
  end if;
  delete from aditok.invite i where i.code = given and i.until > now() returning account into found;
  if found is null then select id into found from aditok.account where recovery = given; end if;
  if found is null then return jsonb_build_object('error', 'wrong_code'); end if;
  return jsonb_build_object('token', aditok.new_device(found));
end $$;

create function public.sync_recovery(token text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token); fresh text := aditok.code(10) || aditok.code(10);
begin
  if here is null then return jsonb_build_object('error', 'sync_unknown'); end if;
  update aditok.account set recovery = aditok.print(fresh) where id = here;
  return jsonb_build_object('recovery', fresh);
end $$;

-- Takes what is new on this device and gives what is new on the others.
--
-- An entry is taken when it changed later than the one that is here, or when the device had already
-- seen that one: then its change is the later one, whatever its clock says. The account's row is
-- locked meanwhile, so the numbers of one learner are in order.
create function public.sync_turn(token text, seen bigint, entries jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token); size int := pg_column_size(entries);
  before bigint; upto bigint; news jsonb; many int;
begin
  if here is null then return jsonb_build_object('error', 'sync_unknown'); end if;
  if jsonb_typeof(entries) <> 'array' or jsonb_array_length(entries) > 300 or size > 2000000 then
    return jsonb_build_object('error', 'sync_too_big');
  end if;
  select last into before from aditok.account where id = here for update;
  if jsonb_array_length(entries) > 0 then
    if aditok.full() or (select bytes from aditok.account where id = here) + size > 60000000 then
      return jsonb_build_object('error', 'sync_full');
    end if;
    insert into aditok.entry as old (account, kind, key, data, gone, at, seq)
    select here, kind, key, data, gone, at, before + row_number() over ()
    from (select distinct on (kind, key) x.kind, x.key, coalesce(x.data, '{}'::jsonb) as data,
            coalesce(x.gone, false) as gone, least(x.at, now()) as at
          from jsonb_to_recordset(entries) as x(kind text, key text, data jsonb, gone boolean, at timestamptz)
          where x.kind in ('me', 'course', 'attempt', 'event', 'log', 'card', 'made')
            and length(x.key) between 1 and 300 and x.at is not null
            and pg_column_size(x.data) <= 200000
          order by kind, key, x.at desc) new
    on conflict (account, kind, key) do update
      set data = excluded.data, gone = excluded.gone, at = excluded.at, seq = excluded.seq
      where old.seq <= sync_turn.seen or excluded.at >= old.at;
    update aditok.account set last = before + jsonb_array_length(entries), bytes = bytes + size,
      seen_at = now() where id = here;
  elsif (select seen_at from aditok.account where id = here) < now() - interval '1 hour' then
    update aditok.account set seen_at = now() where id = here;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
      'kind', kind, 'key', key, 'data', data, 'gone', gone, 'at', at) order by seq), '[]'),
    count(*), max(seq) into news, many, upto
  from (select * from aditok.entry where account = here and seq > sync_turn.seen and seq <= before
        order by seq limit 300) x;
  return jsonb_build_object('entries', news, 'more', many = 300,
    'seen', case when many = 300 then upto
                 else (select last from aditok.account where id = here) end,
    'devices', (select count(*) from aditok.device where account = here));
end $$;

-- Takes this device out, or removes the learner and everything kept here.
create function public.sync_leave(token text, everything boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token);
begin
  if everything then
    delete from aditok.account where id = here;
  else
    delete from aditok.device d where d.token = aditok.print(sync_leave.token);
  end if;
  return '{}'::jsonb;
end $$;

create function public.friends(token text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token);
begin
  if here is null then return jsonb_build_object('error', 'sync_unknown'); end if;
  return (select jsonb_build_object('name', a.name, 'code', a.friend_code,
    'week', aditok.week(here),
    'friends', coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'name', o.name,
        'state', case when f.accepted then 'friend' when f.asker = here then 'asked' else 'asks' end,
        'week', case when f.accepted then aditok.week(o.id) end) order by f.since)
      from aditok.friendship f
      join aditok.account o on o.id = case when f.asker = here then f.asked else f.asker end
      where here in (f.asker, f.asked)), '[]'::jsonb))
    from aditok.account a where a.id = here);
end $$;

-- Friends are off until the learner turns them on and chooses the name that friends see.
create function public.friends_on(token text, name text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token);
begin
  if length(trim(coalesce(name, ''))) not between 1 and 40 then
    return jsonb_build_object('error', 'bad_name');
  end if;
  update aditok.account a set name = trim(friends_on.name),
    friend_code = coalesce(a.friend_code, aditok.code(8)) where a.id = here;
  return public.friends(token);
end $$;

create function public.friends_off(token text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token);
begin
  update aditok.account set friend_code = null where id = here;
  delete from aditok.friendship where here in (asker, asked);
  return public.friends(token);
end $$;

create function public.friend_add(token text, code text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token); other bigint;
begin
  if here is null then return jsonb_build_object('error', 'sync_unknown'); end if;
  if not aditok.may('friend', here::text, 30) then
    return jsonb_build_object('error', 'too_many_tries');
  end if;
  if (select friend_code from aditok.account where id = here) is null then
    return jsonb_build_object('error', 'friends_off');
  end if;
  select id into other from aditok.account where friend_code = aditok.plain(code);
  if other is null then return jsonb_build_object('error', 'wrong_code'); end if;
  if other = here then return jsonb_build_object('error', 'own_code'); end if;
  if (select count(*) from aditok.friendship where here in (asker, asked)) >= 100 then
    return jsonb_build_object('error', 'too_many_friends');
  end if;
  -- Whoever adds somebody who already asked says yes.
  update aditok.friendship set accepted = true where asker = other and asked = here;
  if not found then
    insert into aditok.friendship (asker, asked) values (here, other) on conflict do nothing;
  end if;
  return public.friends(token);
end $$;

create function public.friend_answer(token text, id bigint, yes boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token);
begin
  if yes then
    update aditok.friendship set accepted = true where asker = friend_answer.id and asked = here;
  else
    delete from aditok.friendship where (asker = friend_answer.id and asked = here)
      or (asker = here and asked = friend_answer.id);
  end if;
  return public.friends(token);
end $$;

-- For the daily check that keeps the free project awake.
create function public.awake() returns boolean
language sql security definer set search_path = '' as $$
  select count(*) >= 0 from (select 1 from aditok.account limit 1) x $$;

revoke all on all functions in schema aditok from public;
do $$
declare f regprocedure;
begin
  for f in select p.oid from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in
    ('sync_start', 'sync_invite', 'sync_join', 'sync_recovery', 'sync_turn', 'sync_leave', 'friends',
     'friends_on', 'friends_off', 'friend_add', 'friend_answer', 'awake')
  loop
    execute format('revoke all on function %s from public', f);
    execute format('grant execute on function %s to anon', f);
  end loop;
end $$;
