import 'dart:math';

import 'store.dart';

/// What each kind of practice earns.
const earned = {'review': 2, 'conversation': 25, 'writing': 15, 'pronunciation': 5, 'photo': 5};

const _restDays = 2;
const _skills = ['reading', 'listening', 'vocabulary', 'writing', 'speaking', 'grammar'];
const _enough = 4.0;

String dateText(DateTime day) => day.toIso8601String().substring(0, 10);

DateTime _day(String text) => DateTime.parse('${text}T00:00:00Z');

/// What the learner did and what it adds up to. Every number comes from their own record.
class Progress {
  Progress(this._store);

  final Store _store;

  /// The date where this device is. Kept as midnight UTC, so days can be counted.
  DateTime get today {
    final here = _store.now.toLocal();
    return DateTime.utc(here.year, here.month, here.day);
  }

  void log(String enrolment, String kind, int xp, int seconds) => _store.insert('practice_log', {
    'enrolment_id': enrolment,
    'kind': kind,
    'xp': xp,
    'seconds': min(seconds, 3600),
    'local_date': dateText(today),
    'created_at': _store.now,
  });

  /// Days in a row with practice. Two free days in any seven do not break it.
  static int streak(Set<DateTime> days, DateTime now) {
    var missed = <DateTime>[];
    var count = 0;
    final first = days.fold(now, (a, b) => b.isBefore(a) ? b : a);
    for (var day = now; !day.isBefore(first); day = day.subtract(const Duration(days: 1))) {
      if (days.contains(day)) {
        count++;
      } else if (day != now) {
        missed = [
          for (final m in missed)
            if (m.difference(day).inDays < 7) m,
          day,
        ];
        if (missed.length > _restDays) break;
      }
    }
    return count;
  }

  List<_Day> _days(String enrolment) => [
    for (final r in _store.rows(
      'select local_date as day, sum(xp) as xp, sum(seconds) as seconds, '
      "sum(kind = 'conversation') as talks, sum(kind = 'review') as reviews "
      'from practice_log where enrolment_id = ? group by local_date order by local_date',
      [enrolment],
    ))
      _Day(_day(r['day']), r['xp'], r['seconds'], r['talks'], r['reviews']),
  ];

  Row goal(Row enrolment) => _goal(enrolment, _days(enrolment['id']), today);

  Row _goal(Row enrolment, List<_Day> days, DateTime now) {
    final current = days.where((d) => d.day == now).firstOrNull;
    return {
      'minutes_today': roundEven((current?.seconds ?? 0) / 60),
      'minutes_goal': enrolment['daily_minutes'],
      'streak': streak({for (final d in days) d.day}, now),
      'xp': _sum(days, (d) => d.xp),
    };
  }

  static int _sum(Iterable<_Day> days, int Function(_Day) of) =>
      days.fold(0, (sum, day) => sum + of(day));

  /// Share of recent practice that went well, by skill, with how much it rests on.
  List<Row> _bySkill(String enrolment) {
    final found = {
      for (final r in _store.rows(
        'select skill, sum(weight) as evidence, sum(weight * success) as good, '
        'count(*) as answers from '
        '(select *, row_number() over (partition by skill order by occurred_at desc) as n '
        ' from learning_event where enrolment_id = ?) where n <= 60 group by skill',
        [enrolment],
      ))
        r['skill'] as String: r,
    };
    return [
      for (final skill in _skills)
        () {
          final r = found[skill];
          final evidence = (r?['evidence'] as num? ?? 0).toDouble();
          return {
            'skill': skill,
            'right': r != null && evidence >= _enough
                ? roundTo((r['good'] as num) / evidence, 2)
                : null,
            'answers': r?['answers'] ?? 0,
            'unsure': roundTo(1 / (1 + evidence / 6), 2),
          };
        }(),
    ];
  }

  static List<Row> _challenges(List<_Day> days, DateTime now) {
    final week = now.subtract(Duration(days: now.weekday - 1));
    final month = DateTime.utc(now.year, now.month);
    Iterable<_Day> since(DateTime start) => days.where((d) => !d.day.isBefore(start));
    Row one(String period, String title, int done, int of) => {
      'period': period,
      'title': title,
      'done': done,
      'of': of,
    };
    return [
      one('Today', 'Review 10 words', _sum(since(now), (d) => d.reviews), 10),
      one('This week', 'Talk to Mara 3 times', _sum(since(week), (d) => d.talks), 3),
      one('This month', 'Practise on 12 days', since(month).length, 12),
    ];
  }

  List<Row> _achievements(
    String enrolment, {
    required int everFinished,
    required int lessonsDone,
    required int lessonsTotal,
    required String language,
    required String level,
  }) {
    int count(String what) =>
        _store.row('select count(*) as n from $what', [enrolment])!['n'] as int;
    final goals = [
      ('First lesson finished', everFinished, 1),
      (
        'First conversation with Mara',
        count(
          'conversation where enrolment_id = ? and ended_at is not null and report is not null',
        ),
        1,
      ),
      (
        'Reached a goal in $language without a hint',
        count(
          'conversation c where enrolment_id = ? and goal_met and not exists '
          '(select 1 from turn where conversation_id = c.id and help_used)',
        ),
        1,
      ),
      ('Wrote five texts', count('writing where enrolment_id = ?'), 5),
      (
        'Reached the goal of five scenes',
        count('(select distinct scene_key from conversation where enrolment_id = ? and goal_met)'),
        5,
      ),
      (
        'Ten grammar points or words mastered',
        count("item_state where enrolment_id = ? and status = 'mastered'"),
        10,
      ),
      (
        '50 words that stay for three weeks',
        count('card where enrolment_id = ? and stability >= 21'),
        50,
      ),
      ('Every $level lesson finished', lessonsDone, lessonsTotal),
    ];
    return [
      for (final (title, done, of) in goals) {'title': title, 'done': min(done, of), 'of': of},
    ];
  }

  /// For each scene: ready means its goal was reached without help.
  Map<String, String> readiness(String enrolment) => {
    for (final r in _store.rows(
      'select scene_key, max(goal_met) as met, max(goal_met and not exists '
      '(select 1 from turn t where t.conversation_id = c.id and t.help_used)) as alone '
      'from conversation c where enrolment_id = ? and ended_at is not null group by scene_key',
      [enrolment],
    ))
      r['scene_key']: r['alone'] == 1
          ? 'ready'
          : r['met'] == 1
          ? 'with help'
          : 'not yet',
  };

  /// When the course ends at the daily goal, and at the real pace of the last two weeks.
  static Row _path(Row enrolment, int minutesLeft, List<_Day> days, DateTime now) {
    final recent = days.where((d) => now.difference(d.day).inDays < 14);
    final pace = _sum(recent, (d) => d.seconds) / 60 / 14;
    // Lessons need repeating: reviews and talking take about as long again as the lessons.
    final need = minutesLeft * 2.5;
    String? end(num perDay) =>
        perDay >= 1 ? dateText(now.add(Duration(days: roundEven(need / perDay)))) : null;
    final wanted = enrolment['goal_date'] as String?;
    return {
      'goal': enrolment['goal'],
      'goal_date': wanted,
      'at_goal': end(enrolment['daily_minutes']),
      'at_pace': end(pace),
      'minutes_needed': wanted == null
          ? null
          : roundEven(need / max(1, _day(wanted).difference(now).inDays)),
    };
  }

  /// What was done, and the way to the end of the current level.
  Row overview(
    Row enrolment, {
    required int lessonsDone,
    required int lessonsTotal,
    required int minutesLeft,
    required int everFinished,
    required String language,
    required String level,
  }) {
    final now = today, id = enrolment['id'] as String, days = _days(id);
    final recordings = _store.row(
      "select count(*) as n from practice_log where enrolment_id = ? and kind = 'pronunciation'",
      [id],
    )!;
    final month = days.where((d) => now.difference(d.day).inDays < 30).toList();
    int minutes(Iterable<_Day> of) => roundEven(_sum(of, (d) => d.seconds) / 60);
    return {
      ..._goal(enrolment, days, now),
      'week': [
        for (var n = 6; n >= 0; n--)
          () {
            final day = now.subtract(Duration(days: n));
            return {'day': dateText(day), 'minutes': minutes(days.where((d) => d.day == day))};
          }(),
      ],
      'month': {
        'days': month.length,
        'minutes': minutes(month),
        'talks': _sum(month, (d) => d.talks),
        'reviews': _sum(month, (d) => d.reviews),
      },
      'minutes_total': minutes(days),
      'lessons_done': lessonsDone,
      'lessons_total': lessonsTotal,
      'skills': _bySkill(id),
      'recordings': recordings['n'],
      'challenges': _challenges(days, now),
      'achievements': _achievements(
        id,
        everFinished: everFinished,
        lessonsDone: lessonsDone,
        lessonsTotal: lessonsTotal,
        language: language,
        level: level,
      ),
      'path': _path(enrolment, minutesLeft, days, now),
    };
  }
}

class _Day {
  const _Day(this.day, this.xp, this.seconds, this.talks, this.reviews);

  final DateTime day;
  final int xp, seconds, talks, reviews;
}
