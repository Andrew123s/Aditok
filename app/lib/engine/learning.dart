import 'dart:math';

import 'course.dart';
import 'library.dart';
import 'marking.dart';
import 'progress.dart';
import 'store.dart';

typedef Evidence = ({bool success, double weight, String source, DateTime at});
typedef Known = ({double mastery, double confidence, String status, DateTime last});

/// How well something is known, from its events alone, in time order.
Known estimate(List<Evidence> events) {
  final ordered = [...events]..sort((a, b) => a.at.compareTo(b.at));
  var mastery = 0.0, total = 0.0;
  for (final e in ordered) {
    mastery += 0.5 * e.weight * ((e.success ? 1 : 0) - mastery);
    total += e.weight;
  }
  final good = ordered.where((e) => e.success);
  final mastered =
      mastery >= 0.8 &&
      {for (final e in good) e.source}.length >= 2 &&
      {for (final e in good) dateText(e.at)}.length >= 3;
  return (
    mastery: mastery,
    confidence: 1 - exp(-total / 3),
    status: mastered ? 'mastered' : 'learning',
    last: ordered.last.at,
  );
}

/// Works out again how well an item is known, from everything that was seen of it.
void rebuild(Store store, String enrolment, String item) {
  final events = store.rows(
    'select success, weight, source_kind, occurred_at from learning_event '
    'where enrolment_id = ? and item_id = ? order by occurred_at, id',
    [enrolment, item],
  );
  if (events.isEmpty) {
    store.run('delete from item_state where enrolment_id = ? and item_id = ?', [enrolment, item]);
    return;
  }
  final state = estimate([
    for (final e in events)
      (
        success: e['success'],
        weight: (e['weight'] as num).toDouble(),
        source: e['source_kind'],
        at: e['occurred_at'],
      ),
  ]);
  store.insert(
    'item_state',
    {
      'enrolment_id': enrolment,
      'item_id': item,
      'mastery': state.mastery,
      'confidence': state.confidence,
      'status': state.status,
      'last_seen_at': state.last,
    },
    otherwise:
        'on conflict (enrolment_id, item_id) do update set mastery = excluded.mastery, '
        'confidence = excluded.confidence, status = excluded.status, '
        'last_seen_at = excluded.last_seen_at',
  );
}

const _kinds = {
  'listening': ['listen', 'dictate', 'hear'],
  'reading': ['read', 'sign'],
  'grammar': ['choose', 'build'],
  'writing': ['type'],
  'pictures': ['picture'],
};

/// Answers, mastery, and what to do next. The only writer of learning records.
class Learning {
  Learning(this._store, this._course, this._library, this._progress);

  final Store _store;
  final Course _course;
  final Library _library;
  final Progress _progress;

  Row enrol(String profile, Row body) {
    final first = switch (body) {
      {'unit': final String unit} => _course.units.indexWhere((u) => u.id == unit),
      {'level': final String level} => _course.units.indexWhere((u) => u.cefr == level),
      _ => null,
    };
    if (first == -1) throw const Refusal(404, 'level_not_found');
    final usual = _store.row(
      'select goal, daily_minutes from enrolment order by created_at desc limit 1',
    );
    _store.insert('enrolment', {
      'id': Store.newId(),
      'profile_id': profile,
      'course_id': _course.id,
      'goal': usual?['goal'],
      'daily_minutes': usual?['daily_minutes'] ?? 15,
      'created_at': _store.now,
    }, otherwise: 'on conflict do nothing');
    final here = enrolment['id'];
    for (final MapEntry(:key, :value) in {
      for (final k in const ['goal', 'daily_minutes', 'goal_date', 'variety'])
        if (body.containsKey(k)) k: body[k],
      if (first != null) 'start': _course.units[first].id,
    }.entries) {
      _store.run('update enrolment set $key = ? where id = ?', [value, here]);
    }
    return enrolment..remove('first_unit');
  }

  /// The record for this course. Every language has its own.
  Row get enrolment {
    final here = _store.row(
      'select id, course_id, goal, daily_minutes, first_unit, goal_date, start from enrolment '
      'where course_id = ?',
      [_course.id],
    );
    if (here == null) throw const Refusal(409, 'not_enrolled');
    final String? start = here.remove('start');
    if (start == null) {
      final first = here['first_unit'] = _moved(here['first_unit']);
      _store.run('update enrolment set start = ? where id = ?', [
        _course.units[first].id,
        here['id'],
      ]);
    } else {
      here['first_unit'] = max(0, _course.units.indexWhere((u) => u.id == start));
    }
    return here;
  }

  /// Where a position from version 0.11.0 or older is now: four units came at the end of Pre-A1 and
  /// seven at the end of A1, which had twelve units in German and eleven elsewhere.
  int _moved(int old) {
    final more = switch (old) {
      < 4 => 0,
      _ when old < (_course.tongue.code == 'de' ? 16 : 15) => 4,
      _ => 11,
    };
    return min(old + more, _course.units.length - 1);
  }

  /// The unit to work on: the first from the starting point with a lesson left to finish. At the
  /// end of the course it is the last one.
  CourseUnit get unit {
    final int first = enrolment['first_unit'];
    final done = solved;
    return _course.units
            .where((u) => u.position >= first && !u.lessons.every((x) => x.finished(done)))
            .firstOrNull ??
        _course.units.last;
  }

  /// The unit with this id, or the current one if the course has changed since.
  CourseUnit unitNamed(String id) => _course.units.where((u) => u.id == id).firstOrNull ?? unit;

  String get level => unit.cefr;

  /// How far this course is, in short.
  Row get standing {
    final done = solved, now = level;
    final lessons = _course.lessons.where((x) => x.unit.cefr == now);
    return {
      'level': now,
      'unit': unit.title,
      'variety': _store.row('select variety from enrolment where id = ?', [
        enrolment['id'],
      ])!['variety'],
      'lessons_done': lessons.where((x) => x.finished(done)).length,
      'lessons_total': lessons.length,
    };
  }

  /// Marks one answer and records it once, however often it is sent.
  Row submit(Row sent) {
    final activity = _course.byVersion[sent['activity_version_id']];
    if (activity == null) throw const Refusal(404, 'activity_not_found');
    final String id = sent['id'], here = enrolment['id'];
    final answer = (sent['answer'] as List).cast<String>();
    final bool helped = sent['help_used'] ?? false;
    final marked = mark(activity.kind, activity.body, answer, _course.tongue);
    final correct = marked.outcome == 'correct';
    final sentAt = DateTime.parse(sent['device_time']).toUtc(), now = _store.now;
    final at = sentAt.isBefore(now) ? sentAt : now;
    final int took = sent['duration_ms'] ?? 0;
    _store.insert('attempt', {
      'id': id,
      'enrolment_id': here,
      'activity_id': activity.id,
      'activity_version_id': activity.versionId,
      'answer': answer,
      'outcome': marked.outcome,
      'help_used': helped,
      'duration_ms': took,
      'occurred_at': at,
      'created_at': now,
    }, otherwise: 'on conflict (id) do nothing');
    if (_store.touched == 0) {
      final stored = _store.row('select answer, activity_version_id from attempt where id = ?', [
        id,
      ])!;
      if (stored['activity_version_id'] != activity.versionId || !same(stored['answer'], answer)) {
        throw const Refusal(409, 'attempt_id_used');
      }
    } else {
      for (final item in activity.items) {
        _event(
          here,
          item,
          activity.skill,
          activity.kind,
          correct,
          weightOf(activity.kind, helped: helped),
          at,
          attempt: id,
        );
      }
      final known =
          _store.row(
            "select 1 from attempt where enrolment_id = ? and activity_id = ? and id <> ? "
            "and outcome = 'correct'",
            [here, activity.id, id],
          ) !=
          null;
      // Repeating something easy earns almost nothing.
      final xp = !correct
          ? 0
          : known
          ? 1
          : helped
          ? 5
          : 10;
      _progress.log(here, 'exercise', xp, min(took ~/ 1000, 180));
      if (correct && !known && activity.lesson.finished(solved)) {
        _library.addWordsOf(here, activity.lesson);
      }
    }
    return {
      'id': id,
      'outcome': marked.outcome,
      'message': marked.message,
      if (helped && !correct)
        'solution':
            '${(activity.body['answer'] as List).join(activity.body['join'] ?? ' ')}${activity.body['end'] ?? ''}',
    };
  }

  /// Evidence from free speech or writing.
  void note(String item, String skill, bool success, double weight) =>
      _event(enrolment['id'], item, skill, skill, success, weight, _store.now);

  void _event(
    String enrolment,
    String item,
    String skill,
    String source,
    bool success,
    double weight,
    DateTime at, {
    String? attempt,
  }) {
    _store.insert('learning_event', {
      'enrolment_id': enrolment,
      'item_id': item,
      'attempt_id': attempt,
      'skill': skill,
      'source_kind': source,
      'success': success,
      'weight': weight,
      'occurred_at': at,
    });
    rebuild(_store, enrolment, item);
  }

  /// Takes back the latest mistake counted against something, because it was none.
  void takeBack(String item) {
    final String here = enrolment['id'];
    _store.run(
      'delete from learning_event where id = (select max(id) from learning_event '
      "where enrolment_id = ? and item_id = ? and source_kind = 'speaking' and not success)",
      [here, item],
    );
    rebuild(_store, here, item);
  }

  /// What went wrong lately and is not firm yet.
  List<String> weakest([int limit = 4]) {
    final rows = _store.rows(
      'select item_id, mastery from item_state s where enrolment_id = ? and mastery < 0.6 and '
      'exists (select 1 from learning_event e where e.enrolment_id = s.enrolment_id '
      'and e.item_id = s.item_id and not e.success)',
      [enrolment['id']],
    );
    final found = [
      for (final r in rows)
        if (_course.items[r['item_id']] case final item?)
          (name: item.name, mastery: r['mastery'] as double),
    ];
    found.sort((a, b) {
      final by = a.mastery.compareTo(b.mastery);
      return by != 0 ? by : a.name.compareTo(b.name);
    });
    return [for (final x in found.take(limit)) x.name];
  }

  Set<String> get solved => {
    for (final r in _store.rows(
      "select distinct activity_id from attempt where enrolment_id = ? and outcome = 'correct'",
      [enrolment['id']],
    ))
      r['activity_id'],
  };

  /// Every unit is open. One is current: the first with a lesson left to finish.
  Row map() {
    final int first = enrolment['first_unit'];
    final done = solved;
    var found = false;
    final units = <Row>[];
    for (final unit in _course.units) {
      final String state;
      if (unit.lessons.every((x) => x.finished(done))) {
        state = 'done';
      } else if (unit.position < first) {
        state = 'skipped';
      } else if (found) {
        state = 'open';
      } else {
        state = 'current';
        found = true;
      }
      units.add({
        ...unit.shown,
        'state': state,
        'lessons': [
          for (final x in unit.lessons)
            {'id': x.id, 'title': x.title, 'minutes': x.minutes, 'done': x.finished(done)},
        ],
      });
    }
    return {'id': _course.id, 'level': level, 'units': units};
  }

  Row lesson(String id) {
    final lesson = _course.lesson(id);
    if (lesson == null) throw const Refusal(404, 'lesson_not_found');
    final done = solved;
    return {
      'id': lesson.id,
      'title': lesson.title,
      'minutes': lesson.minutes,
      'intro': lesson.intro,
      'course_id': _course.id,
      'unit_title': lesson.unit.title,
      'activities': [
        for (final a in lesson.activities) {...a.shown, 'done': done.contains(a.id)},
      ],
    };
  }

  /// Eight exercises for one skill: weak points first, then what was not seen for longest.
  Row practice(String skill) {
    final done = solved, here = enrolment['id'];
    final reached = {
      for (final u in map()['units'] as List)
        if (u['state'] != 'open') u['id'],
    };
    final kinds = _kinds[skill] ?? [for (final each in _kinds.values) ...each];
    final mastery = {
      for (final r in _store.rows(
        'select item_id, mastery from item_state where enrolment_id = ?',
        [here],
      ))
        r['item_id']: r['mastery'] as double,
    };
    final seen = {
      for (final r in _store.rows(
        'select activity_id, max(occurred_at) as seen_at from attempt where enrolment_id = ? '
        'group by activity_id',
        [here],
      ))
        r['activity_id']: r['seen_at'] as DateTime,
    };
    // Someone who starts at B1 first practises B1, and then what is just below it.
    final now = _course.levels.indexOf(level);
    int below(Activity a) => now - _course.levels.indexOf(a.lesson.unit.cefr);
    final all = [
      for (final a in _course.activities)
        if (kinds.contains(a.kind) && reached.contains(a.lesson.unit.id))
          (
            a: a,
            mastery:
                a.items
                    .map((i) => mastery[i])
                    .nonNulls
                    .fold<double?>(null, (low, x) => low == null ? x : min(low, x)) ??
                1.0,
            seen: seen[a.id],
          ),
    ];
    all.sort((x, y) {
      if ((x.seen == null) != (y.seen == null)) return x.seen == null ? 1 : -1;
      if (x.seen == null && below(x.a) != below(y.a)) return below(x.a).compareTo(below(y.a));
      final weak = x.mastery.compareTo(y.mastery);
      if (weak != 0) return weak;
      final old = x.seen == null ? 0 : x.seen!.compareTo(y.seen!);
      return old != 0 ? old : x.a.id.compareTo(y.a.id);
    });
    // Questions about one text stay together, so it is read or heard once.
    final chosen = all.take(8).indexed.toList()
      ..sort((x, y) {
        final (a, b) = (x.$2.a, y.$2.a);
        final title = ('${a.body['title'] ?? ''}').compareTo('${b.body['title'] ?? ''}');
        if (title != 0) return title;
        final kind = a.kind.compareTo(b.kind);
        return kind != 0 ? kind : x.$1.compareTo(y.$1);
      });
    return {
      'title': '${skill[0].toUpperCase()}${skill.substring(1)}',
      'unit_title': 'Practice',
      'minutes': 5,
      'intro': <String, Object>{},
      'activities': [
        for (final (_, x) in chosen) {...x.a.shown, 'done': false, 'solved': done.contains(x.a.id)},
      ],
    };
  }

  /// Two questions for each unit, from easy to hard.
  List<(int, Activity)> get _questions => [
    for (final unit in _course.units)
      ...() {
        final fit = [
          for (final lesson in unit.lessons)
            for (final (n, a) in lesson.activities.indexed)
              if (a.kind == 'choose' &&
                  a.skill == 'grammar' &&
                  (a.body['options'] as List).length == 3)
                (n, a),
        ];
        // Late in a lesson is harder.
        int by(int place, Activity x, Activity y) => place != 0 ? place : x.id.compareTo(y.id);
        fit.sort((x, y) => by(y.$1.compareTo(x.$1), x.$2, y.$2));
        final two = fit.take(2).toList()..sort((x, y) => by(x.$1.compareTo(y.$1), x.$2, y.$2));
        return [for (final (_, a) in two) (unit.position, a)];
      }(),
  ];

  Row placement() => {
    'questions': [
      for (final (unit, a) in _questions)
        {'unit': unit, 'cefr': _course.units[unit].cefr, 'done': false, ...a.shown},
    ],
    'first_unit': enrolment['first_unit'],
  };

  /// Starts at the first unit that was not fully right, or after the hardest one that was. Units
  /// without an answer were not asked about. Every unit stays open.
  Row place(Map<String, dynamic> answers) {
    final asked = _asked(answers);
    final missed = [
      for (final MapEntry(key: unit, value: right) in asked.entries)
        if (!right) unit,
    ];
    final first = missed.isNotEmpty
        ? missed.reduce(min)
        : asked.isEmpty
        ? enrolment['first_unit'] as int
        : min(asked.keys.reduce(max) + 1, _course.units.length - 1);
    _store.run('update enrolment set start = ? where id = ?', [
      _course.units[first].id,
      enrolment['id'],
    ]);
    return {
      'first_unit': first,
      'title': _course.units[first].title,
      'cefr': _course.units[first].cefr,
    };
  }

  /// Whether these answers are right, so that the test can go on with harder or easier units.
  Row allRight(Map<String, dynamic> answers) {
    final asked = _asked(answers);
    return {'right': asked.isNotEmpty && asked.values.every((right) => right)};
  }

  /// For each unit asked about, whether every answer was right.
  Map<int, bool> _asked(Map<String, dynamic> answers) {
    final asked = <int, bool>{};
    for (final (unit, a) in _questions) {
      final given = answers[a.versionId];
      if (given == null) continue;
      asked[unit] = (asked[unit] ?? true) && same(a.body['answer'], [given]);
    }
    return asked;
  }

  Row home() {
    final here = enrolment, done = solved;
    final now = level;
    final lessons = _course.lessons.where((x) => x.unit.cefr == now);
    final following = _course.lessons
        .where((x) => x.unit.position >= here['first_unit'] && !x.finished(done))
        .firstOrNull;
    return {
      'today': _progress.goal(here),
      'words_due': _library.countDue(here['id']),
      'weak': [
        for (final name in weakest(2)) {'name': name},
      ],
      'missed': _missed(),
      'next_lesson': following == null
          ? null
          : {
              'id': following.id,
              'title': following.title,
              'minutes': following.minutes,
              'exercises_left': following.activities.where((a) => !done.contains(a.id)).length,
            },
      'lessons_done': lessons.where((x) => x.finished(done)).length,
      'lessons_total': lessons.length,
      'level': now,
    };
  }

  Row progress() {
    final done = solved, now = level;
    final lessons = _course.lessons.where((x) => x.unit.cefr == now);
    var finished = 0, left = 0;
    for (final lesson in lessons) {
      lesson.finished(done) ? finished++ : left += lesson.minutes;
    }
    return {
      ..._progress.overview(
        enrolment,
        lessonsDone: finished,
        lessonsTotal: lessons.length,
        minutesLeft: left,
        everFinished: _course.lessons.where((x) => x.finished(done)).length,
        language: _course.name,
        level: now,
      ),
      'level': now,
      'weak': [
        for (final name in weakest()) {'name': name},
      ],
    };
  }

  /// The latest sentence whose last unaided attempt had a wrong form, with the gap left open.
  ///
  /// Fixing it after reading the hint does not clear it. Getting it right without help does.
  Row? _missed() {
    final latest = _store.rows(
      'select activity_id, outcome, occurred_at from (select *, row_number() over '
      '(partition by activity_id order by occurred_at desc, created_at desc) as n '
      "from attempt where enrolment_id = ? and not help_used) where n = 1 and outcome = 'form' "
      'order by occurred_at desc',
      [enrolment['id']],
    );
    for (final row in latest) {
      final activity = _course.byId[row['activity_id']];
      final gap = activity?.body['gap'];
      if (activity == null || gap == null) continue;
      final marks = List.filled(activity.items.length, '?').join(', ');
      final times = _store.row(
        'select count(distinct e.attempt_id) as n from learning_event e '
        'join attempt t on t.id = e.attempt_id '
        "where e.enrolment_id = ? and t.outcome = 'form' and e.occurred_at > ? "
        'and e.item_id in ($marks)',
        [enrolment['id'], _store.now.subtract(const Duration(days: 7)), ...activity.items],
      )!;
      return {
        'activity_id': activity.id,
        'lesson_id': activity.lesson.id,
        'minutes': activity.lesson.minutes,
        'before': gap['before'],
        'after': gap['after'],
        'times_this_week': times['n'],
        'last_tried_at': row['occurred_at'],
      };
    }
    return null;
  }
}
