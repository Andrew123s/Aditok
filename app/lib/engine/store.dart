import 'dart:convert';
import 'dart:math';

import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

typedef Row = Map<String, dynamic>;

/// Why a request cannot be done, in the same words as the server uses.
class Refusal implements Exception {
  const Refusal(this.status, this.code);

  final int status;
  final String code;
}

/// What an AI made for the learner: scenes, lessons and paths, and results of exam practice.
const _madeTable = '''
create table made (
  id text primary key, enrolment_id text not null references enrolment on delete cascade,
  kind text not null, data text not null, created_at int not null);
create index made_by_kind on made (enrolment_id, kind, created_at desc);
''';

/// For sync, which `Sync` turns on by adding the one row of `sync`. From then on every change of
/// what the devices share leaves a note in `outbox`: which row it was, when, and whether it is gone.
/// Rows whose own number means nothing on another device have a `sid`.
final _syncTables = [
  'alter table learning_event add column sid text;',
  'alter table practice_log add column sid text;',
  'create unique index event_sid on learning_event (sid);',
  'create unique index log_sid on practice_log (sid);',
  '''
create table sync (
  id int primary key check (id = 1), seen int not null, devices int not null default 1,
  synced_at int);
create table outbox (
  kind text not null, key text not null, gone int not null default 0, at int not null,
  n int not null default 1, primary key (kind, key));
''',
  _noted('insert', 'attempt', 'attempt', 'new.id'),
  _noted('insert', 'learning_event', 'event', 'new.sid', when: 'new.attempt_id is null', sid: true),
  _noted('delete', 'learning_event', 'event', 'old.sid', when: 'old.sid is not null'),
  _noted('insert', 'practice_log', 'log', 'new.sid', sid: true),
  for (final how in const ['insert', 'update']) ...[
    _noted(how, 'enrolment', 'course', 'new.course_id'),
    _noted(how, 'card', 'card', "course_id || '|' || new.target", of: 'new.enrolment_id'),
    _noted(how, 'made', 'made', 'new.id'),
  ],
  _noted('delete', 'card', 'card', "course_id || '|' || old.target", of: 'old.enrolment_id'),
  _noted('update', 'preference', 'me', "'me'"),
  _noted('update', 'profile', 'me', "'me'", when: 'new.display_name <> old.display_name'),
].join('\n');

/// Notes a change of [table]. With [of], [key] is made from the course of that enrolment. With
/// [sid], the new row gets its own first.
String _noted(
  String how,
  String table,
  String kind,
  String key, {
  String when = 'true',
  String? of,
  bool sid = false,
}) {
  const now = "cast(unixepoch('subsec') * 1000000 as int)";
  final named = sid ? '(select sid from $table where id = new.id)' : key;
  return '''
create trigger ${table}_${how}_noted after $how on $table
when exists (select 1 from sync) and $when begin
  ${sid ? 'update $table set sid = coalesce(sid, lower(hex(randomblob(16)))) where id = new.id;' : ''}
  insert into outbox (kind, key, gone, at)
  select '$kind', $named, ${how == 'delete' ? 1 : 0}, $now
  ${of == null ? '' : 'from enrolment e where e.id = $of'} ${of == null ? 'where true' : ''}
  on conflict (kind, key) do update set gone = excluded.gone, at = excluded.at, n = n + 1;
end;''';
}

const _schema = '''
create table profile (
  id text primary key, display_name text not null, interface_language text not null default 'en',
  time_zone text not null default 'UTC', course_id text, age_confirmed_at int not null, created_at int not null);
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
  first_unit int not null default 0, created_at int not null, variety text, start text,
  unique (profile_id, course_id));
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
  item_id text, target text not null, meaning text not null, source text not null, memory text,
  stability real not null default 0, misses int not null default 0, due_at int not null,
  reviewed_at int, created_at int not null, unique (enrolment_id, target));
create table conversation (
  id text primary key, enrolment_id text not null references enrolment on delete cascade,
  scene_key text not null, goal_met int not null default 0, report text,
  started_at int not null, ended_at int);
create table turn (
  id text primary key, conversation_id text not null references conversation on delete cascade,
  position int not null, speaker text not null, text text not null, meaning text, spoken_ms int,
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
$_madeTable''';

/// From the version that taught only German. Its course now has four units for beginners in front.
const _manyLanguages = '''
alter table card rename column german to target;
alter table card rename column english to meaning;
alter table turn rename column english to meaning;
update conversation set report =
  replace(replace(report, '"german":', '"target":'), '"english":', '"meaning":');
alter table profile add column course_id text;
update profile set course_id = (select course_id from enrolment);
update enrolment set first_unit = first_unit + 4;
alter table enrolment add column variety text;
$_madeTable''';

/// The starting point was a position, which moved when a course got more units. Now it is the id of
/// a unit. `Learning.enrolment` fills it in, because only a course knows its units.
const _startByUnit = 'alter table enrolment add column start text;';

const _yesNo = {
  'streaks_on',
  'xp_on',
  'reminders_on',
  'keep_history',
  'slow_speech',
  'immersion',
  'granted',
  'help_used',
  'success',
  'goal_met',
  'disputed',
};
const _structured = {'answer', 'memory', 'report', 'found', 'feedback', 'data'};

/// The learner's own record, in one file on this device.
///
/// Times are kept as microseconds. Reading turns them, yes-or-no columns and structured columns
/// back into what they mean.
class Store {
  Store(String path, {DateTime Function()? clock})
    : _db = path.isEmpty ? sqlite3.openInMemory() : sqlite3.open(path),
      _clock = clock ?? DateTime.now {
    _db.execute('pragma foreign_keys = on');
    change(() {
      if (_db.userVersion == 0) _db.execute(_schema);
      if (_db.userVersion == 1) _db.execute(_manyLanguages);
      if (_db.userVersion case 1 || 2) _db.execute(_startByUnit);
      if (_db.userVersion < 4) _db.execute(_syncTables);
      _db.userVersion = 4;
    });
  }

  static const tables = [
    'profile',
    'preference',
    'consent',
    'enrolment',
    'attempt',
    'learning_event',
    'item_state',
    'card',
    'conversation',
    'turn',
    'writing',
    'tutor_memory',
    'practice_log',
    'content_report',
    'made',
  ];

  final Database _db;
  final DateTime Function() _clock;

  DateTime get now => _clock().toUtc();

  static String newId() => const Uuid().v4();

  /// Everything inside happens, or nothing does.
  T change<T>(T Function() work) {
    if (!_db.autocommit) return work();
    _db.execute('begin immediate');
    try {
      final result = work();
      _db.execute('commit');
      return result;
    } catch (_) {
      _db.execute('rollback');
      rethrow;
    }
  }

  void run(String sql, [List<Object?> values = const []]) =>
      _db.execute(sql, [for (final value in values) _plain(value)]);

  /// How many rows the last change touched.
  int get touched => _db.updatedRows;

  List<Row> rows(String sql, [List<Object?> values = const []]) => [
    for (final row in _db.select(sql, [for (final value in values) _plain(value)]))
      {for (final MapEntry(:key, :value) in row.entries) key: _meaning(key, value)},
  ];

  Row? row(String sql, [List<Object?> values = const []]) => rows(sql, values).firstOrNull;

  void insert(String table, Row values, {String otherwise = ''}) => run(
    'insert into $table (${values.keys.join(', ')}) '
    'values (${List.filled(values.length, '?').join(', ')}) $otherwise',
    [...values.values],
  );

  /// Replaces everything by what an export holds. If anything does not fit, nothing changes.
  void restore(Row backup) => change(() {
    final profiles = backup['profile'] as List;
    if (profiles.length != 1) throw const FormatException('not a backup');
    _db.execute('delete from profile');
    for (final table in tables) {
      final columns = {
        for (final c in _db.select('pragma table_info($table)')) c['name'] as String,
      };
      for (final Row row in backup[table] as List? ?? const []) {
        insert(table, {
          for (final MapEntry(:key, :value) in row.entries)
            if (columns.contains(key))
              key: key.endsWith('_at') && value is String ? DateTime.parse(value) : value,
        });
      }
    }
  });

  void close() => _db.close();

  static Object? _plain(Object? value) => switch (value) {
    DateTime() => value.microsecondsSinceEpoch,
    bool() => value ? 1 : 0,
    List() || Map() => jsonEncode(value),
    _ => value,
  };

  static Object? _meaning(String column, Object? value) {
    if (value == null) return null;
    if (column.endsWith('_at')) {
      return DateTime.fromMicrosecondsSinceEpoch(value as int, isUtc: true);
    }
    if (_yesNo.contains(column)) return value != 0;
    if (_structured.contains(column)) return jsonDecode(value as String);
    return value;
  }
}

/// Rounds halves to the even neighbour, as the server does.
int roundEven(double x) {
  final low = x.floor();
  final rest = x - low;
  if (rest != 0.5) return x.round();
  return low.isEven ? low : low + 1;
}

double roundTo(double x, int places) {
  final by = pow(10, places);
  return roundEven(x * by) / by;
}
