-- Voice and video calls between two partners of the language exchange, through LiveKit.
--
-- Sound and picture never come here. This file only decides who may call whom, says that somebody
-- is calling, and signs the ticket that LiveKit asks for. The key for that is in Supabase's vault
-- under the names livekit_url, livekit_key and livekit_secret. Without it there are no calls.

create table aditok.call (
  id bigint generated always as identity primary key,
  pair bigint not null references aditok.pair on delete cascade,
  caller bigint not null references aditok.exchange on delete cascade,
  room uuid not null default gen_random_uuid(), video boolean not null,
  at timestamptz not null default now(), answered_at timestamptz, ended_at timestamptz);
create unique index call_once on aditok.call (pair) where ended_at is null;
create index call_by_pair on aditok.call (pair);
create index call_by_caller on aditok.call (caller);
alter table aditok.call enable row level security;

create function aditok.secret(called text) returns text
language plpgsql stable set search_path = '' as $$
begin
  return (select nullif(trim(d.decrypted_secret), '') from vault.decrypted_secrets d
    where d.name = called limit 1);
end $$;

create function aditok.calls_work() returns boolean
language sql stable set search_path = '' as $$
  select aditok.secret('livekit_url') is not null and aditok.secret('livekit_key') is not null
    and aditok.secret('livekit_secret') is not null $$;

-- It rings for a minute. A call may last half an hour; the rest is for a lost connection.
create function aditok.live(c aditok.call) returns boolean
language sql stable set search_path = '' as $$
  select c.ended_at is null and case when c.answered_at is null
    then c.at > now() - interval '1 minute' else c.answered_at > now() - interval '35 minutes' end $$;

create function aditok.base64url(given bytea) returns text
language sql immutable set search_path = '' as $$
  select translate(encode(given, 'base64'), E'+/=\n', '-_') $$;

-- Lets one person into one room, for the next two minutes, with microphone and camera only.
create function aditok.ticket(room uuid, who bigint) returns text
language plpgsql stable set search_path = '' as $$
declare said text; now_at bigint := extract(epoch from now());
begin
  said := aditok.base64url(convert_to('{"alg":"HS256","typ":"JWT"}', 'utf8')) || '.' ||
    aditok.base64url(convert_to(jsonb_build_object(
      'iss', aditok.secret('livekit_key'), 'sub', who::text, 'nbf', now_at - 60, 'exp', now_at + 120,
      'video', jsonb_build_object('room', room, 'roomJoin', true, 'canSubscribe', true,
        'canPublish', true, 'canPublishData', false,
        'canPublishSources', jsonb_build_array('camera', 'microphone')),
      'roomConfig', jsonb_build_object('maxParticipants', 2, 'emptyTimeout', 60,
        'departureTimeout', 20))::text, 'utf8'));
  return said || '.' || aditok.base64url(extensions.hmac(convert_to(said, 'utf8'),
    convert_to(aditok.secret('livekit_secret'), 'utf8'), 'sha256'));
end $$;

-- Calls a partner, or takes the call when the partner is calling. With `answer` it only takes one,
-- so that a call that has just ended does not turn into a new one.
create function public.exchange_call(token text, id bigint, video boolean, answer boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token); chat bigint; c aditok.call;
begin
  if here is null then return jsonb_build_object('error', 'sync_unknown'); end if;
  if aditok.stopped(here) or aditok.stopped(exchange_call.id) then
    return jsonb_build_object('error', case when aditok.stopped(here) then 'exchange_stopped'
      else 'partner_gone' end);
  end if;
  if not aditok.calls_work() then return jsonb_build_object('error', 'calls_off'); end if;
  if not aditok.may('call', here::text, 20) then
    return jsonb_build_object('error', 'too_many_tries');
  end if;
  chat := aditok.partners(here, exchange_call.id);
  if chat is null then return jsonb_build_object('error', 'partner_gone'); end if;
  -- One at a time, so that both calling at once meet in one call.
  perform 1 from aditok.pair p where p.id = chat for update;
  update aditok.call o set ended_at = now()
    where o.pair = chat and o.ended_at is null and not aditok.live(o);
  select * into c from aditok.call o where o.pair = chat and o.ended_at is null;
  if not found then
    if answer then return jsonb_build_object('error', 'call_over'); end if;
    insert into aditok.call (pair, caller, video) values (chat, here, coalesce(exchange_call.video, false))
    returning * into c;
    -- So that a partner who was away sees it.
    insert into aditok.message (pair, sender, key, body)
    values (chat, here, gen_random_uuid(), case when c.video then 'Video call' else 'Voice call' end);
  elsif c.caller <> here and c.answered_at is null then
    update aditok.call o set answered_at = now() where o.id = c.id;
  end if;
  return jsonb_build_object('url', aditok.secret('livekit_url'), 'ticket', aditok.ticket(c.room, here));
end $$;

-- Hangs up, says no, or stops ringing.
create function public.exchange_hang_up(token text, id bigint) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare here bigint := aditok.owner(token);
begin
  if here is null then return jsonb_build_object('error', 'sync_unknown'); end if;
  update aditok.call c set ended_at = now()
    where c.pair = aditok.partners(here, exchange_hang_up.id) and c.ended_at is null;
  return '{}'::jsonb;
end $$;

-- As before, and with the call that is going on.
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
  return jsonb_build_object('messages', news, 'calls', aditok.calls_work(),
    'call', (select jsonb_build_object('mine', c.caller = here, 'video', c.video,
        'answered', c.answered_at is not null)
      from aditok.call c where c.pair = chat.id and aditok.live(c)));
end $$;

create or replace function public.awake() returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  delete from aditok.call where at < now() - interval '1 day';
  delete from aditok.recording where at < now() - interval '30 days';
  delete from aditok.message where at < now() - interval '90 days';
  delete from aditok.report where decided_at < now() - interval '180 days';
  return true;
end $$;

revoke all on all functions in schema aditok from public;
revoke all on function public.exchange_call(text, bigint, boolean, boolean),
  public.exchange_hang_up(text, bigint) from public;
grant execute on function public.exchange_call(text, bigint, boolean, boolean),
  public.exchange_hang_up(text, bigint) to anon;
