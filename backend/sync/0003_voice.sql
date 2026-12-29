-- Voice messages in the language exchange.
--
-- A recording belongs to a message, whose text is "Voice message" for apps that cannot play it.
-- Recordings are large and the database is small, so they go after 30 days, and each person has
-- room for about the last twenty minutes of what they said. The message itself stays.

alter table aditok.message add column ms int check (ms between 1 and 61000);

create table aditok.recording (
  message bigint primary key references aditok.message on delete cascade,
  sender bigint not null references aditok.exchange on delete cascade,
  sound bytea not null check (octet_length(sound) <= 500000),
  at timestamptz not null default now());
alter table aditok.recording alter column sound set storage external; -- it is compressed already
create index recording_by_sender on aditok.recording (sender, message);

-- What the reported person said, because the chat ends with the report.
create table aditok.evidence (
  report bigint not null references aditok.report on delete cascade,
  message bigint not null, at timestamptz not null, sound bytea not null,
  primary key (report, message));
alter table aditok.evidence alter column sound set storage external;

alter table aditok.recording enable row level security;
alter table aditok.evidence enable row level security;

create function aditok.partners(here bigint, other bigint) returns bigint
language sql stable set search_path = '' as $$
  select p.id from aditok.pair p where p.accepted
    and (p.asker, p.asked) in ((here, other), (other, here)) $$;

create function public.exchange_say(token text, id bigint, key uuid, ms int, sound text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token); chat bigint; bytes bytea; written bigint;
begin
  if here is null then return jsonb_build_object('error', 'sync_unknown'); end if;
  if aditok.stopped(here) then return jsonb_build_object('error', 'exchange_stopped'); end if;
  if length(coalesce(sound, '')) not between 100 and 670000
    or coalesce(ms, 0) not between 1 and 61000 then
    return jsonb_build_object('error', 'recording_too_long');
  end if;
  if not aditok.may('say', here::text, 40) then
    return jsonb_build_object('error', 'too_many_tries');
  end if;
  begin
    bytes := decode(sound, 'base64');
  exception when others then return jsonb_build_object('error', 'bad_recording');
  end;
  -- Only the one format that the app makes: WAV with four bits for each sample.
  if octet_length(bytes) > 500000 or substr(bytes, 1, 4) <> 'RIFF'::bytea
    or substr(bytes, 9, 8) <> 'WAVEfmt '::bytea or substr(bytes, 21, 2) <> '\x1100'::bytea then
    return jsonb_build_object('error', 'bad_recording');
  end if;
  -- Voice may not take the room that sync needs.
  if aditok.full()
    or (select coalesce(sum(octet_length(r.sound)), 0) from aditok.recording r) > 200000000 then
    return jsonb_build_object('error', 'voice_full');
  end if;
  chat := aditok.partners(here, exchange_say.id);
  if chat is null then return jsonb_build_object('error', 'partner_gone'); end if;
  insert into aditok.message (pair, sender, key, body, ms)
  values (chat, here, exchange_say.key, 'Voice message', exchange_say.ms)
  on conflict do nothing returning message.id into written;
  if written is null then return '{}'::jsonb; end if;
  insert into aditok.recording (message, sender, sound) values (written, here, bytes);
  delete from aditok.recording r using (
      select o.message, sum(octet_length(o.sound)) over (order by o.message desc) as so_far
      from aditok.recording o where o.sender = here) x
    where x.message = r.message and x.so_far > 10000000;
  return '{}'::jsonb;
end $$;

create function public.exchange_hear(token text, id bigint, message bigint) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token); chat bigint; bytes bytea;
begin
  if here is null then return jsonb_build_object('error', 'sync_unknown'); end if;
  if not aditok.may('hear', here::text, 200) then
    return jsonb_build_object('error', 'too_many_tries');
  end if;
  chat := aditok.partners(here, exchange_hear.id);
  if chat is null then return jsonb_build_object('error', 'partner_gone'); end if;
  select r.sound into bytes from aditok.recording r join aditok.message m on m.id = r.message
    where r.message = exchange_hear.message and m.pair = chat;
  if bytes is null then return jsonb_build_object('error', 'recording_gone'); end if;
  return jsonb_build_object('sound', translate(encode(bytes, 'base64'), E'\n', ''));
end $$;

-- As before, and with the length of a voice message.
create or replace function public.exchange_read(token text, id bigint, after bigint) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token); chat aditok.pair; news jsonb; newest bigint;
begin
  if here is null then return jsonb_build_object('error', 'sync_unknown'); end if;
  select * into chat from aditok.pair p where p.id = aditok.partners(here, exchange_read.id);
  if not found then return jsonb_build_object('error', 'partner_gone'); end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'mine', m.sender = here,
      'text', m.body, 'at', m.at, 'ms', m.ms) order by m.id), '[]'), max(m.id) into news, newest
  from (select * from aditok.message m where m.pair = chat.id and m.id > exchange_read.after
        order by m.id desc limit 100) m;
  if newest is not null then
    update aditok.pair p set asker_read = case when asker = here then newest else asker_read end,
      asked_read = case when asked = here then newest else asked_read end where p.id = chat.id;
  end if;
  return jsonb_build_object('messages', news);
end $$;

-- As before, and keeps what the reported person said in those messages.
create or replace function public.exchange_report(token text, id bigint, reason text, note text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token); them aditok.exchange; chat bigint; made bigint;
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
    (select coalesce(jsonb_agg(jsonb_build_object('at', m.at,
       'text', m.body || case when m.ms is null then '' else ' ' || m.id end,
       'who', case when m.sender = here then 'reporter' else 'reported' end) order by m.id), '[]')
     from (select * from aditok.message m where m.pair = chat order by m.id desc limit 50) m))
  returning report.id into made;
  insert into aditok.evidence (report, message, at, sound)
  select made, m.id, m.at, r.sound
  from (select * from aditok.message m where m.pair = chat order by m.id desc limit 50) m
  join aditok.recording r on r.message = m.id where m.sender = them.account;
  perform aditok.part(here, them.account);
  return public.exchange(token);
end $$;

create or replace function public.awake() returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  delete from aditok.recording where at < now() - interval '30 days';
  delete from aditok.message where at < now() - interval '90 days';
  delete from aditok.report where decided_at < now() - interval '180 days';
  return true;
end $$;

revoke all on all functions in schema aditok from public;
revoke all on function public.exchange_say(text, bigint, uuid, int, text),
  public.exchange_hear(text, bigint, bigint) from public;
grant execute on function public.exchange_say(text, bigint, uuid, int, text),
  public.exchange_hear(text, bigint, bigint) to anon;
