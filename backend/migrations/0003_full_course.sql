-- Words carry what the library shows. Lessons can open with an explanation and new words.
alter table learning_item add column detail jsonb not null default '{}';
alter table lesson add column intro jsonb not null default '{}';
alter table unit add column writing_task text, add column scene_key text;
alter table activity drop constraint activity_kind_check;
alter table activity add constraint activity_kind_check check
  (kind in ('build', 'choose', 'hear', 'picture', 'dictate', 'type', 'read', 'listen'));

alter table enrolment add column first_unit int not null default 0,
  add column goal_date date;
alter table preference
  add column corrections text not null default 'important'
    check (corrections in ('immediate', 'important', 'end')),
  add column slow_speech boolean not null default false,
  add column immersion boolean not null default false;

-- Evidence can come from talking and writing, not only from exercises.
alter table learning_event alter column attempt_id drop not null;

-- One word or phrase to review. Words of finished lessons and words the learner saved.
create table card (
  id uuid primary key default gen_random_uuid(),
  enrolment_id uuid not null references enrolment on delete cascade,
  item_id uuid references learning_item,
  german text not null check (char_length(german) between 1 and 200),
  english text not null check (char_length(english) between 1 and 300),
  source text not null check (source in ('lesson', 'mara', 'photo', 'reading', 'own')),
  memory jsonb,
  stability real not null default 0,
  misses int not null default 0,
  due_at timestamptz not null default now(),
  reviewed_at timestamptz,
  created_at timestamptz not null default now(),
  unique (enrolment_id, german)
);
create index on card (enrolment_id, due_at);

create table conversation (
  id uuid primary key default gen_random_uuid(),
  enrolment_id uuid not null references enrolment on delete cascade,
  scene_key text not null,
  goal_met boolean not null default false,
  report jsonb,
  started_at timestamptz not null default now(),
  ended_at timestamptz
);

create table turn (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references conversation on delete cascade,
  position int not null,
  speaker text not null check (speaker in ('mara', 'learner')),
  text text not null,
  english text,
  spoken_ms int,
  second_text text,
  help_used boolean not null default false,
  corrections jsonb,
  disputed boolean not null default false,
  created_at timestamptz not null default now(),
  unique (conversation_id, position)
);

create table writing (
  id uuid primary key default gen_random_uuid(),
  enrolment_id uuid not null references enrolment on delete cascade,
  task text not null,
  text text not null,
  feedback jsonb not null,
  created_at timestamptz not null default now()
);

create table tutor_memory (
  id uuid primary key default gen_random_uuid(),
  enrolment_id uuid not null references enrolment on delete cascade,
  text text not null check (char_length(text) between 1 and 300),
  created_at timestamptz not null default now(),
  unique (enrolment_id, text)
);

-- What earned XP and filled the daily goal.
create table practice_log (
  id bigint generated always as identity primary key,
  enrolment_id uuid not null references enrolment on delete cascade,
  kind text not null check (kind in
    ('exercise', 'review', 'conversation', 'writing', 'pronunciation', 'photo')),
  xp int not null check (xp >= 0),
  seconds int not null check (seconds >= 0),
  local_date date not null,
  created_at timestamptz not null default now()
);
create index on practice_log (enrolment_id, local_date);

create table content_report (
  id uuid primary key default gen_random_uuid(),
  profile_id uuid not null references profile on delete cascade,
  target text not null,
  reason text not null check (char_length(reason) between 1 and 500),
  created_at timestamptz not null default now()
);

-- When a learner says a correction was wrong, its evidence is taken back.
grant delete on learning_event to aditok_api;
grant select, insert, update, delete on card, conversation, turn, writing, tutor_memory,
  practice_log, content_report to aditok_api;
do $$ declare t text; begin
  foreach t in array array['card', 'conversation', 'writing', 'tutor_memory', 'practice_log'] loop
    execute format('alter table %I enable row level security', t);
    execute format('create policy own on %I using (enrolment_id in
      (select id from enrolment where profile_id = current_profile()))', t);
  end loop;
end $$;
alter table turn enable row level security;
create policy own on turn using (conversation_id in (select id from conversation));
alter table content_report enable row level security;
create policy own on content_report using (profile_id = current_profile());
