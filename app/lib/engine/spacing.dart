import 'dart:math';

import 'store.dart';

enum Answer { again, hard, good, easy }

/// What is known about one word: how long it lasts and how hard it is.
class Memory {
  const Memory({
    this.state = 1,
    this.step = 0,
    this.stability,
    this.difficulty,
    this.due,
    this.last,
  });

  factory Memory.from(Row? j) => j == null
      ? const Memory()
      : Memory(
          state: j['state'],
          step: j['step'],
          stability: (j['stability'] as num?)?.toDouble(),
          difficulty: (j['difficulty'] as num?)?.toDouble(),
          due: DateTime.parse(j['due']),
          last: j['last_review'] == null ? null : DateTime.parse(j['last_review']),
        );

  /// 1 while it is new, 2 once it is known, 3 after it was forgotten.
  final int state;
  final int? step;
  final double? stability, difficulty;
  final DateTime? due, last;

  Row toJson() => {
    'state': state,
    'step': step,
    'stability': stability,
    'difficulty': difficulty,
    'due': due?.toIso8601String(),
    'last_review': last?.toIso8601String(),
  };
}

/// When a word returns, by FSRS-6 with its standard weights and a goal of 90% remembered.
///
/// The formulas are those of github.com/open-spaced-repetition/py-fsrs (MIT licence), which the
/// server uses.
class Spacing {
  Spacing({Random? chance}) : _chance = chance ?? Random();

  /// Always the plain interval, for tests.
  Spacing.exact() : _chance = null;

  static const _w = [
    0.212, 1.2931, 2.3065, 8.2956, 6.4133, 0.8334, 3.0194, 0.001, 1.8722, 0.1666, 0.796, //
    1.4835, 0.0614, 0.2629, 1.6483, 0.6014, 1.8729, 0.5425, 0.0912, 0.0658, 0.1542,
  ];
  static const _goal = 0.9, _longest = 36500;
  static const _learning = [Duration(minutes: 1), Duration(minutes: 10)];
  static const _relearning = [Duration(minutes: 10)];
  static final double _decay = -_w[20];
  static final double _factor = pow(0.9, 1 / _decay) - 1;

  final Random? _chance;

  /// How likely the word is still known, from 0 to 1.
  double known(Memory m, DateTime now) {
    if (m.last == null || m.stability == null) return 0;
    final days = max(0, now.difference(m.last!).inDays);
    return pow(1 + _factor * days / m.stability!, _decay).toDouble();
  }

  Memory review(Memory m, Answer answer, DateTime now) {
    final n = answer.index + 1;
    final (stability, difficulty) = _learned(m, n, now);
    final steps = m.state == 1 ? _learning : _relearning;
    var state = m.state;
    var step = m.step;
    Duration wait;
    Duration days() => Duration(days: _interval(stability));
    if (m.state == 2) {
      if (answer == Answer.again) {
        (state, step, wait) = (3, 0, _relearning[0]);
      } else {
        wait = days();
      }
    } else {
      switch (answer) {
        case Answer.again:
          (step, wait) = (0, steps[0]);
        case Answer.hard when step == 0:
          wait = steps.length == 1 ? steps[0] * 1.5 : (steps[0] + steps[1]) ~/ 2;
        case Answer.hard:
          wait = steps[step!];
        case Answer.good when step! + 1 < steps.length:
          step = step + 1;
          wait = steps[step];
        case Answer.good || Answer.easy:
          (state, step, wait) = (2, null, days());
      }
    }
    if (state == 2) wait = _spread(wait);
    return Memory(
      state: state,
      step: step,
      stability: stability,
      difficulty: difficulty,
      due: now.add(wait),
      last: now,
    );
  }

  (double, double) _learned(Memory m, int n, DateTime now) {
    final s = m.stability, d = m.difficulty;
    if (s == null || d == null) {
      return (_w[n - 1], _firstDifficulty(n).clamp(1.0, 10.0));
    }
    final sameDay = m.last != null && now.difference(m.last!).inDays < 1;
    final next = sameDay ? _shortTerm(s, n) : _longTerm(s, d, known(m, now), n);
    final harder = d + (10 - d) * -(_w[6] * (n - 3)) / 9;
    final difficulty = _w[7] * _firstDifficulty(4) + (1 - _w[7]) * harder;
    return (max(next, 0.001), difficulty.clamp(1.0, 10.0));
  }

  double _firstDifficulty(int n) => _w[4] - exp(_w[5] * (n - 1)) + 1;

  double _shortTerm(double s, int n) {
    final grows = exp(_w[17] * (n - 3 + _w[18])) * pow(s, -_w[19]);
    return s * (n >= 2 ? max(grows, 1.0) : grows);
  }

  double _longTerm(double s, double d, double known, int n) {
    if (n == 1) {
      final long = _w[11] * pow(d, -_w[12]) * (pow(s + 1, _w[13]) - 1) * exp((1 - known) * _w[14]);
      return min(long, s / exp(_w[17] * _w[18]));
    }
    final hard = n == 2 ? _w[15] : 1.0, easy = n == 4 ? _w[16] : 1.0;
    return s *
        (1 +
            exp(_w[8]) * (11 - d) * pow(s, -_w[9]) * (exp((1 - known) * _w[10]) - 1) * hard * easy);
  }

  int _interval(double stability) =>
      roundEven(stability / _factor * (pow(_goal, 1 / _decay) - 1)).clamp(1, _longest);

  /// Moves a longer wait by a little, so that words learned together do not all return together.
  Duration _spread(Duration wait) {
    final days = wait.inDays;
    if (_chance == null || days < 3) return wait;
    var most = 1.0;
    for (final (start, end, share) in [(2.5, 7.0, 0.15), (7.0, 20.0, 0.1), (20.0, 1e9, 0.05)]) {
      most += share * max(min(days.toDouble(), end) - start, 0);
    }
    final last = min(roundEven(days + most), _longest);
    final first = min(max(2, roundEven(days - most)), last);
    return Duration(days: first + _chance.nextInt(last - first + 1));
  }
}
