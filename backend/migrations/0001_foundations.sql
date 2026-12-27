-- People. Every table holding personal data has row rules; see the end of this file.
create table profile (
  id uuid primary key,
  display_name text not null check (char_length(display_name) between 1 and 60),
  interface_language text not null default 'en',
  time_zone text not null default 'UTC',
  age_confirmed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table preference (
  profile_id uuid primary key references profile on delete cascade,
  streaks_on boolean not null default true,
  xp_on boolean not null default true,
  reminders_on boolean not null default false,
  keep_history boolean not null default true,
  updated_at timestamptz not null default now()
);

-- Append-only: a change of mind adds a row, so the history can be shown.
create table consent (
  id bigint generated always as identity primary key,
  profile_id uuid not null references profile on delete cascade,
  purpose text not null check (purpose in ('recordings', 'quality_review', 'research', 'training')),
  granted boolean not null,
  notice_version text not null,
  decided_at timestamptz not null default now()
);
create index on consent (profile_id, purpose, id desc);

-- Course content.
create table language (
  code text primary key,
  name text not null,
  direction text not null default 'ltr' check (direction in ('ltr', 'rtl'))
);

create table course (
  id uuid primary key,
  language_code text not null references language,
  taught_in text not null references language,
  name text not null
);

create table unit (
  id uuid primary key,
  course_id uuid not null references course on delete cascade,
  cefr text not null,
  position int not null,
  title text not null,
  example text not null,
  unique (course_id, position) deferrable initially deferred
);

create table lesson (
  id uuid primary key,
  unit_id uuid not null references unit on delete cascade,
  position int not null,
  title text not null,
  minutes int not null check (minutes > 0),
  unique (unit_id, position) deferrable initially deferred
);

create table learning_item (
  id uuid primary key,
  language_code text not null references language,
  kind text not null check (kind in ('word', 'phrase', 'grammar', 'sound', 'can_do')),
  name text not null,
  cefr text not null
);

create table activity (
  id uuid primary key,
  lesson_id uuid references lesson on delete cascade,
  position int not null,
  kind text not null check (kind in ('build', 'choose')),
  skill text not null
);

create table activity_version (
  id uuid primary key,
  activity_id uuid not null references activity on delete cascade,
  version int not null,
  body jsonb not null,
  status text not null check (status in ('draft', 'checked', 'published', 'retired')),
  created_at timestamptz not null default now(),
  unique (activity_id, version)
);
create unique index one_live_version on activity_version (activity_id)
  where status in ('checked', 'published');

create table activity_item (
  activity_id uuid not null references activity on delete cascade,
  item_id uuid not null references learning_item,
  primary key (activity_id, item_id)
);

-- Learning record. learning_event is the source of truth; item_state is rebuilt from it.
create table enrolment (
  id uuid primary key default gen_random_uuid(),
  profile_id uuid not null references profile on delete cascade,
  course_id uuid not null references course,
  goal text,
  daily_minutes int not null default 15 check (daily_minutes between 5 and 240),
  created_at timestamptz not null default now(),
  unique (profile_id, course_id)
);

create table attempt (
  id uuid primary key,
  enrolment_id uuid not null references enrolment on delete cascade,
  activity_version_id uuid not null references activity_version,
  answer jsonb not null,
  outcome text not null check (outcome in ('correct', 'form', 'order', 'wrong')),
  help_used boolean not null,
  duration_ms int not null,
  occurred_at timestamptz not null,
  created_at timestamptz not null default now()
);
create index on attempt (enrolment_id, occurred_at desc);

create table learning_event (
  id bigint generated always as identity primary key,
  enrolment_id uuid not null references enrolment on delete cascade,
  item_id uuid not null references learning_item,
  attempt_id uuid not null references attempt on delete cascade,
  skill text not null,
  source_kind text not null,
  success boolean not null,
  weight real not null,
  occurred_at timestamptz not null
);
create index on learning_event (enrolment_id, item_id, occurred_at);

create table item_state (
  enrolment_id uuid not null references enrolment on delete cascade,
  item_id uuid not null references learning_item,
  mastery real not null,
  confidence real not null,
  status text not null check (status in ('learning', 'mastered')),
  last_seen_at timestamptz not null,
  primary key (enrolment_id, item_id)
);

-- Operations. No learner id and no content.
create table ai_call (
  id bigint generated always as identity primary key,
  task text not null,
  provider text not null,
  model text not null,
  prompt_version text not null,
  tokens_in int not null default 0,
  tokens_out int not null default 0,
  cost_usd numeric(12, 6) not null default 0,
  delay_ms int not null,
  outcome text not null check (outcome in ('ok', 'error', 'timeout', 'bad_output')),
  created_at timestamptz not null default now()
);
create index on ai_call (created_at);

-- The API signs in as aditok_api, which does not own the tables, so row rules always apply to it.
do $$ begin
  if not exists (select from pg_roles where rolname = 'aditok_api') then
    create role aditok_api nologin;
  end if;
end $$;

create function current_profile() returns uuid language sql stable as
  $$ select nullif(current_setting('app.profile_id', true), '')::uuid $$;

grant usage on schema public to aditok_api;
grant select on language, course, unit, lesson, learning_item, activity, activity_version,
  activity_item to aditok_api;
grant select, insert, update, delete on profile, preference, enrolment, item_state to aditok_api;
grant select, insert on consent, attempt, learning_event, ai_call to aditok_api;

alter table profile enable row level security;
create policy own on profile using (id = current_profile());

do $$ declare t text; begin
  foreach t in array array['preference', 'consent', 'enrolment'] loop
    execute format('alter table %I enable row level security', t);
    execute format('create policy own on %I using (profile_id = current_profile())', t);
  end loop;
  foreach t in array array['attempt', 'learning_event', 'item_state'] loop
    execute format('alter table %I enable row level security', t);
    execute format('create policy own on %I using (enrolment_id in
      (select id from enrolment where profile_id = current_profile()))', t);
  end loop;
end $$;
