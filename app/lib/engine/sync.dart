import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'learning.dart' show rebuild;
import 'store.dart';

/// Where devices of one learner, friends and partners of the exchange meet. The key only names the project, it opens nothing by itself.
class Meeting {
  const Meeting(this.address, this.key);

  /// Null when the app was built without one. Then sync and friends are not offered.
  static Meeting? get built => _address.isEmpty ? null : const Meeting(_address, _key);

  static const _address = String.fromEnvironment('SYNC_URL'),
      _key = String.fromEnvironment('SYNC_KEY');

  final String address, key;
}

/// Keeps the record on this device and on the learner's other devices the same.
///
/// The record here always comes first: every change is written to it, and the store notes in its
/// outbox what the other devices do not know yet. Answers are only ever added. Of anything that can
/// change, such as a word's next review, the later version stays. Conversations with Mara, texts
/// the learner wrote and the AI keys stay on the device.
///
/// Friends and the exchange use the same meeting place, but no sync: [enter] makes the learner a
/// member there, and the record stays here until [start] or [join].
class Sync extends ChangeNotifier {
  Sync(this._store, this._http, this._meeting, this._read, this._write);

  final Store _store;
  final http.Client _http;
  final Meeting? _meeting;

  /// The token that says whose device this is, in the device's own safe place.
  final Future<String?> Function() _read;
  final Future<void> Function(String? token) _write;

  static const _most = 200, _mostBytes = 400000;
  static const _pause = Duration(seconds: 4), _often = Duration(minutes: 2);

  Timer? _timer;
  Future<void>? _running;
  String? _problem;

  bool get offered => _meeting != null;
  bool get on => _state != null;
  Row? get _state => _store.row('select * from sync');

  Row get status => {
    'offered': offered,
    'on': on,
    'devices': _state?['devices'] ?? 0,
    'synced_at': _state?['synced_at'],
    'waiting': _store.row('select count(*) as n from outbox')!['n'],
    'problem': _problem,
  };

  /// Asks the meeting place. Says why when it cannot, in the words of [Refusal].
  Future<Row> ask(String what, [Row body = const {}]) async {
    final meeting = _meeting ?? (throw const Refusal(503, 'sync_not_offered'));
    final http.Response reply;
    // A recording may need longer over a slow connection, but the app itself waits a minute.
    final patience = Duration(seconds: what == 'exchange_say' || what == 'exchange_hear' ? 55 : 30);
    try {
      reply = await _http
          .post(
            Uri.parse('${meeting.address}/rest/v1/rpc/$what'),
            headers: {'apikey': meeting.key, 'Content-Type': 'application/json'},
            body: jsonEncode(body, toEncodable: _text),
          )
          .timeout(patience);
    } on Exception {
      throw const Refusal(503, 'no_internet');
    }
    if (reply.statusCode != 200) {
      debugPrint('$what: ${reply.statusCode} ${reply.body}');
      throw const Refusal(503, 'sync_not_now');
    }
    final Row answer = jsonDecode(utf8.decode(reply.bodyBytes));
    if (answer['error'] case final String code) {
      if (code == 'sync_unknown') await forget();
      throw Refusal(code == 'sync_unknown' ? 410 : 422, code);
    }
    return answer;
  }

  /// Whether the meeting place knows this device, with sync or without.
  Future<bool> get member async => offered && await _read() != null;

  /// The same for what only a member may ask.
  Future<Row> askAsMember(String what, [Row body = const {}]) async {
    final token = await _read();
    if (token == null) throw const Refusal(409, 'sync_is_off');
    return ask(what, {'token': token, ...body});
  }

  /// Makes the learner a member and copies nothing. True if they were not one before.
  Future<bool> enter(String name) async {
    if (await member) return false;
    await _write((await ask('sync_start', {'name': name}))['token']);
    return true;
  }

  /// The first device. Returns the recovery code, which is shown once.
  Future<String> start(String name) async {
    Row? begun;
    if (await member) {
      try {
        begun = await askAsMember('sync_recovery');
      } on Refusal catch (refusal) {
        if (refusal.code != 'sync_unknown') rethrow;
      }
    }
    if (begun == null) {
      begun = await ask('sync_start', {'name': name});
      await _write(begun['token']);
    }
    _begin(joins: false);
    // The code has to be shown even if the first meeting fails. The next one makes up for it.
    await now().catchError((_) {});
    return begun['recovery'];
  }

  /// One more device of a learner, with a code from another device. [ready] runs when the code was
  /// right, before anything arrives, and [undo] if nothing did.
  Future<void> join(
    String code, {
    required void Function() ready,
    required void Function() undo,
  }) async {
    final before = await _read();
    final begun = await ask('sync_join', {'code': code});
    ready();
    await _write(begun['token']);
    _begin(joins: true);
    try {
      await now();
    } on Refusal {
      await _part();
      if (before != null) await _write(before);
      undo();
      rethrow;
    }
    // What this device was before, such as a partner in the exchange, ends with that.
    if (before != null) {
      await askAsMember('sync_replace', {'old': before}).then((_) {}, onError: (_) {});
    }
  }

  /// From now on the store notes every change. What is here already is noted once. A device that
  /// joins lets the others' name, settings and goals stand.
  void _begin({required bool joins}) => _store.change(() {
    _stop();
    _store
      ..run('insert into sync (id, seen) values (1, 0)')
      ..run(
        'update learning_event set sid = lower(hex(randomblob(16))) '
        'where sid is null and attempt_id is null',
      )
      ..run('update practice_log set sid = lower(hex(randomblob(16))) where sid is null');
    final first = joins ? '0' : 'created_at';
    for (final (kind, key, at, from) in [
      ('me', "'me'", first, 'profile'),
      ('course', 'course_id', first, 'enrolment'),
      ('attempt', 'id', 'created_at', 'attempt'),
      ('event', 'sid', 'occurred_at', 'learning_event where attempt_id is null'),
      ('log', 'sid', 'created_at', 'practice_log'),
      (
        'card',
        "e.course_id || '|' || target",
        'coalesce(reviewed_at, c.created_at)',
        'card c join enrolment e on e.id = enrolment_id',
      ),
      ('made', 'id', 'created_at', 'made'),
    ]) {
      _store.run("insert into outbox (kind, key, at) select '$kind', $key, $at from $from");
    }
  });

  void _stop() => _store
    ..run('delete from sync')
    ..run('delete from outbox');

  /// Ends sync here without telling anybody. The record on this device stays.
  Future<void> forget() async {
    _timer?.cancel();
    _timer = null;
    _stop();
    await _write(null);
  }

  /// Ends sync on this device, or removes everything from the meeting place. The last device stays
  /// a member, or nobody could get to its friends and partners any more.
  Future<void> leave({required bool everything}) async {
    if (!everything) {
      if (!on) return;
      if (_state!['devices'] > 1) return _part();
      _timer?.cancel();
      _timer = null;
      return _stop();
    }
    if (!await member) return forget();
    try {
      await askAsMember('sync_leave', {'everything': true});
    } on Refusal catch (refusal) {
      // It has to reach the meeting place, unless nothing is there.
      if (refusal.code != 'sync_unknown') rethrow;
    }
    await forget();
  }

  /// Takes only this device out. It can leave without internet.
  Future<void> _part() async {
    await askAsMember('sync_leave', {'everything': false}).then((_) {}, onError: (_) {});
    await forget();
  }

  /// Something changed, or a screen was opened. Soon the devices meet, once for many changes.
  void soon({required bool changed}) {
    final state = offered ? _state : null;
    if (state == null || _timer != null || _running != null) return;
    final DateTime? last = state['synced_at'];
    if (!changed && last != null && _store.now.difference(last) < _often) return;
    _timer = Timer(_pause, () {
      _timer = null;
      now().ignore();
    });
  }

  /// Sends and fetches everything that is new. Throws a [Refusal] when that is not possible now.
  Future<void> now() async {
    if (!on) throw const Refusal(409, 'sync_is_off');
    await (_running ??= _meet().whenComplete(() => _running = null));
  }

  Future<void> _meet() async {
    var fresh = false;
    try {
      for (var more = true; more;) {
        final sent = _waiting();
        final reply = await askAsMember('sync_turn', {
          'seen': _state!['seen'],
          'entries': [for (final x in sent) x.$2],
        });
        // Sync may have been ended while the answer was on its way.
        if (!on) return;
        final entries = (reply['entries'] as List).cast<Row>();
        _store.change(() {
          for (final (note, _) in sent) {
            _store.run('delete from outbox where kind = ? and key = ? and n = ?', [
              note['kind'],
              note['key'],
              note['n'],
            ]);
          }
          _take(entries);
          _store.run('update sync set seen = ?, devices = ?, synced_at = ?', [
            reply['seen'],
            reply['devices'],
            _store.now,
          ]);
        });
        fresh = fresh || entries.isNotEmpty;
        more = reply['more'] || (sent.isNotEmpty && _waiting().isNotEmpty);
      }
      _problem = null;
    } on Refusal catch (refusal) {
      _problem = refusal.code;
      rethrow;
    } finally {
      if (fresh) notifyListeners();
    }
  }

  static Object? _text(Object? value) =>
      value is DateTime ? value.toUtc().toIso8601String() : throw ArgumentError.value(value);

  // What leaves the device

  /// The next notes from the outbox, each with what it says about the record.
  List<(Row, Row)> _waiting() {
    final found = <(Row, Row)>[];
    var bytes = 0;
    for (final note in _store.rows('select * from outbox order by at, key limit $_most')) {
      final gone = note['gone'] == 1;
      final data = gone ? const <String, dynamic>{} : _data(note['kind'], note['key']);
      if (data == null) {
        _store.run('delete from outbox where kind = ? and key = ?', [note['kind'], note['key']]);
        continue;
      }
      bytes += jsonEncode(data, toEncodable: _text).length;
      if (bytes > _mostBytes && found.isNotEmpty) break;
      found.add((
        note,
        {
          'kind': note['kind'],
          'key': note['key'],
          'gone': gone,
          'at': DateTime.fromMicrosecondsSinceEpoch(note['at'], isUtc: true),
          'data': data,
        },
      ));
    }
    return found;
  }

  static const _inCourse = 'from enrolment e join';

  Row? _data(String kind, String key) => switch (kind) {
    'me' => _store.row(
      'select display_name, age_confirmed_at, course_id, streaks_on, xp_on, reminders_on, '
      'keep_history, corrections, slow_speech, immersion '
      'from profile p join preference on profile_id = p.id',
    ),
    'course' => _store.row(
      'select goal, daily_minutes, goal_date, first_unit, start, variety, created_at '
      'from enrolment where course_id = ?',
      [key],
    ),
    'attempt' => switch (_store.row(
      'select course_id, a.* $_inCourse attempt a on e.id = enrolment_id where a.id = ?',
      [key],
    )) {
      null => null,
      final attempt => {
        ...attempt..remove('enrolment_id'),
        'events': _store.rows(
          'select item_id, skill, source_kind, success, weight from learning_event '
          'where attempt_id = ? order by id',
          [key],
        ),
      },
    },
    'event' => _store.row(
      'select course_id, item_id, skill, source_kind, success, weight, occurred_at '
      '$_inCourse learning_event on e.id = enrolment_id where sid = ?',
      [key],
    ),
    // The database reads `day` and `xp` for the weekly score.
    'log' => _store.row(
      'select course_id, kind, xp, seconds, local_date as day, l.created_at '
      '$_inCourse practice_log l on e.id = enrolment_id where sid = ?',
      [key],
    ),
    'card' => _store.row(
      'select item_id, meaning, source, memory, stability, misses, due_at, reviewed_at, '
      "c.created_at $_inCourse card c on e.id = enrolment_id where course_id || '|' || target = ?",
      [key],
    ),
    'made' => _store.row(
      'select course_id, kind, data, m.created_at '
      '$_inCourse made m on e.id = enrolment_id where m.id = ?',
      [key],
    ),
    _ => null,
  };

  // What arrives

  void _take(List<Row> entries) {
    final profile = _store.row('select id from profile')?['id'] as String?;
    if (profile == null) return;
    final courses = {
      for (final r in _store.rows('select id, course_id from enrolment'))
        r['course_id'] as String: r['id'] as String,
    };
    String enrolment(String course, [Row? as]) => courses.putIfAbsent(course, () {
      final id = Store.newId();
      _store.insert('enrolment', {
        'id': id,
        'profile_id': profile,
        'course_id': course,
        'daily_minutes': 15,
        'created_at': _store.now,
      });
      _clear('course', course);
      return id;
    });
    final moved = <(String, String)>{};
    for (final Row entry in entries) {
      final String kind = entry['kind'], key = entry['key'];
      final note = _store.row('select at from outbox where kind = ? and key = ?', [kind, key]);
      if (note != null && note['at'] > DateTime.parse(entry['at']).microsecondsSinceEpoch) continue;
      final Row data = {
        for (final MapEntry(key: name, :value) in (entry['data'] as Row).entries)
          name: name.endsWith('_at') && value is String ? DateTime.parse(value) : value,
      };
      final bool gone = entry['gone'];
      switch (kind) {
        case 'me':
          _takeMe(data);
        case 'course':
          enrolment(key);
          _update('enrolment', data, 'course_id = ?', [key]);
        case 'attempt':
          final here = enrolment(data.remove('course_id'));
          final events = (data.remove('events') as List).cast<Row>();
          _store.insert('attempt', {
            ...data,
            'enrolment_id': here,
          }, otherwise: 'on conflict (id) do nothing');
          if (_store.touched == 0) break;
          for (final event in events) {
            _store.insert('learning_event', {
              ...event,
              'enrolment_id': here,
              'attempt_id': key,
              'occurred_at': data['occurred_at'],
            });
            moved.add((here, event['item_id']));
          }
        case 'event':
          final old = _store.row('select enrolment_id, item_id from learning_event where sid = ?', [
            key,
          ]);
          if (gone && old != null) {
            _store.run('delete from learning_event where sid = ?', [key]);
            moved.add((old['enrolment_id'], old['item_id']));
          } else if (!gone && old == null) {
            final here = enrolment(data.remove('course_id'));
            _store.insert('learning_event', {...data, 'enrolment_id': here, 'sid': key});
            moved.add((here, data['item_id']));
          }
        case 'log':
          if (_store.row('select 1 from practice_log where sid = ?', [key]) != null) break;
          final here = enrolment(data.remove('course_id'));
          _store.insert('practice_log', {
            ...data..['local_date'] = data.remove('day'),
            'enrolment_id': here,
            'sid': key,
          });
        case 'card':
          final cut = key.indexOf('|');
          final here = enrolment(key.substring(0, cut)), target = key.substring(cut + 1);
          final which = [here, target];
          if (gone) {
            _store.run('delete from card where enrolment_id = ? and target = ?', which);
            break;
          }
          _store.insert('card', {
            ...data,
            'id': Store.newId(),
            'enrolment_id': here,
            'target': target,
          }, otherwise: 'on conflict (enrolment_id, target) do nothing');
          if (_store.touched == 0) _update('card', data, 'enrolment_id = ? and target = ?', which);
        case 'made':
          final here = enrolment(data.remove('course_id'));
          _store.insert('made', {
            ...data,
            'id': key,
            'enrolment_id': here,
          }, otherwise: 'on conflict (id) do update set kind = excluded.kind');
      }
      // Writing it here noted it as news. The others know it already.
      _clear(kind, key);
    }
    for (final (enrolment, item) in moved) {
      rebuild(_store, enrolment, item);
    }
  }

  void _clear(String kind, String key) =>
      _store.run('delete from outbox where kind = ? and key = ?', [kind, key]);

  void _update(String table, Row data, String where, List<Object?> which) => _store.run(
    'update $table set ${data.keys.map((k) => '$k = ?').join(', ')} where $where',
    [...data.values, ...which],
  );

  /// The course in use belongs to the device. Another device's fills in only where there is none.
  void _takeMe(Row data) {
    final name = data.remove('display_name'), course = data.remove('course_id');
    _store.run(
      'update profile set display_name = ?, age_confirmed_at = ?, '
      'course_id = coalesce(course_id, ?)',
      [name, data.remove('age_confirmed_at'), course],
    );
    _update('preference', data, 'true', const []);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
