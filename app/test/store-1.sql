-- The database as version 0.3.1 made it, with a short record.
create table profile (
  id text primary key, display_name text not null, interface_language text not null default 'en',
  time_zone text not null default 'UTC', age_confirmed_at int not null, created_at int not null);
create table preference (
  profile_id text primary key references profile on delete cascade,
  streaks_on int not null default 1, xp_on int not null default 1,
  reminders_on int not null default 0, keep_history int not null default 1,
  corrections text not null default 'important', slow_speech int not null default 0,
  immersion int not null default 0);
create table consent (
  id integer primary key, profile_id text not null references profile on delete cascade,
  purpose text not null, granted int not null, notice_version text not null,
  decided_at int not null);
create table enrolment (
  id text primary key, profile_id text not null references profile on delete cascade,
  course_id text not null, goal text, daily_minutes int not null, goal_date text,
  first_unit int not null default 0, created_at int not null, unique (profile_id, course_id));
create table attempt (
  id text primary key, enrolment_id text not null references enrolment on delete cascade,
  activity_id text not null, activity_version_id text not null, answer text not null,
  outcome text not null, help_used int not null, duration_ms int not null,
  occurred_at int not null, created_at int not null);
create index attempt_by_time on attempt (enrolment_id, occurred_at desc);
create table learning_event (
  id integer primary key, enrolment_id text not null references enrolment on delete cascade,
  item_id text not null, attempt_id text references attempt on delete cascade,
  skill text not null, source_kind text not null, success int not null, weight real not null,
  occurred_at int not null);
create index event_by_item on learning_event (enrolment_id, item_id, occurred_at);
create table item_state (
  enrolment_id text not null references enrolment on delete cascade, item_id text not null,
  mastery real not null, confidence real not null, status text not null,
  last_seen_at int not null, primary key (enrolment_id, item_id));
create table card (
  id text primary key, enrolment_id text not null references enrolment on delete cascade,
  item_id text, german text not null, english text not null, source text not null, memory text,
  stability real not null default 0, misses int not null default 0, due_at int not null,
  reviewed_at int, created_at int not null, unique (enrolment_id, german));
create table conversation (
  id text primary key, enrolment_id text not null references enrolment on delete cascade,
  scene_key text not null, goal_met int not null default 0, report text,
  started_at int not null, ended_at int);
create table turn (
  id text primary key, conversation_id text not null references conversation on delete cascade,
  position int not null, speaker text not null, text text not null, english text, spoken_ms int,
  second_text text, help_used int not null default 0, found text,
  disputed int not null default 0, created_at int not null, unique (conversation_id, position));
create table writing (
  id text primary key, enrolment_id text not null references enrolment on delete cascade,
  task text not null, text text not null, feedback text not null, created_at int not null);
create table tutor_memory (
  id text primary key, enrolment_id text not null references enrolment on delete cascade,
  text text not null, created_at int not null, unique (enrolment_id, text));
create table practice_log (
  id integer primary key, enrolment_id text not null references enrolment on delete cascade,
  kind text not null, xp int not null, seconds int not null, local_date text not null,
  created_at int not null);
create index log_by_day on practice_log (enrolment_id, local_date);
create table content_report (
  id text primary key, profile_id text not null references profile on delete cascade,
  target text not null, reason text not null, created_at int not null);
insert into profile (id, display_name, age_confirmed_at, created_at) values ('p', 'Ada', 1, 1);
insert into preference (profile_id) values ('p');
insert into enrolment (id, profile_id, course_id, daily_minutes, created_at) values ('e', 'p', 'c', 15, 1);
insert into card (id, enrolment_id, german, english, source, due_at, created_at)
  values ('w', 'e', 'der Bruder', 'brother', 'lesson', 1, 1);
insert into conversation (id, enrolment_id, scene_key, report, started_at, ended_at)
  values ('t', 'e', 'meet', '{"went_well":"","next_step":"","words":[{"german":"die Tante","english":"aunt"}],"seconds":60,"words_said":3,"different_words":3,"words_a_minute":null,"turns":1,"help_used":0}', 1, 2);
insert into turn (id, conversation_id, position, speaker, text, english, created_at)
  values ('u', 't', 1, 'mara', 'Hallo!', 'Hello!', 1);
pragma user_version = 1;
