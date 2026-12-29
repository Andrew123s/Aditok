import 'dart:math';

import 'course.dart';
import 'spacing.dart';
import 'store.dart';

/// The learner's words: what is due, how well each one is known, and where it came from.
class Library {
  Library(this._store, this._course, this._spacing);

  final Store _store;
  final Course _course;
  final Spacing _spacing;

  String _status(Row card, DateTime now) {
    if (card['reviewed_at'] == null) return 'new';
    final memory = Memory.from(card['memory']);
    if (card['misses'] >= 2 || _spacing.known(memory, now) < 0.8) return 'slipping';
    return card['stability'] >= 21 ? 'strong' : 'learning';
  }

  Row _shown(Row card, DateTime now) {
    final detail = _course.items[card['item_id']]?.detail ?? const {};
    return {
      'id': card['id'],
      'target': card['target'],
      'meaning': card['meaning'],
      'source': card['source'],
      'status': _status(card, now),
      'due': !(card['due_at'] as DateTime).isAfter(now),
      'plural': detail['plural'] ?? '',
      'picture': detail['picture'] ?? '',
      'unit': detail['unit'] ?? '',
      'latin': ?detail['latin'],
      'ipa': ?detail['ipa'],
    };
  }

  List<Row> words(String enrolment) => [
    for (final card in _store.rows(
      'select * from card where enrolment_id = ? order by due_at, created_at, target',
      [enrolment],
    ))
      _shown(card, _store.now),
  ];

  int countDue(String enrolment) => _store.row(
    'select count(*) as n from card where enrolment_id = ? and due_at <= ?',
    [enrolment, _store.now],
  )!['n'];

  /// The words most at risk first. Each says when it returns for every answer.
  List<Row> due(String enrolment) {
    final now = _store.now;
    return [
      for (final card in _store.rows(
        'select * from card where enrolment_id = ? and due_at <= ? '
        'order by reviewed_at is null, stability, created_at, target limit 20',
        [enrolment, now],
      ))
        {
          ..._shown(card, now),
          'returns_in_minutes': {
            for (final answer in Answer.values)
              answer.name: max(
                1,
                roundEven(
                  _spacing
                          .review(Memory.from(card['memory']), answer, now)
                          .due!
                          .difference(now)
                          .inSeconds /
                      60,
                ),
              ),
          },
        },
    ];
  }

  /// Returns the enrolment the word belongs to, and when it is due again.
  (String, DateTime) review(String id, Answer answer) {
    final card = _store.row('select * from card where id = ?', [id]);
    if (card == null) throw const Refusal(404, 'word_not_found');
    final now = _store.now;
    final after = _spacing.review(Memory.from(card['memory']), answer, now);
    final int misses = card['misses'];
    _store.run(
      'update card set memory = ?, stability = ?, misses = ?, due_at = ?, reviewed_at = ? '
      'where id = ?',
      [
        after.toJson(),
        after.stability,
        answer == Answer.again ? misses + 1 : max(0, misses - 1),
        after.due,
        now,
        id,
      ],
    );
    return (card['enrolment_id'], after.due!);
  }

  void save(String enrolment, String target, String meaning, String source, {String? item}) =>
      _store.insert('card', {
        'id': Store.newId(),
        'enrolment_id': enrolment,
        'item_id': item,
        'target': target,
        'meaning': meaning,
        'source': source,
        'due_at': _store.now,
        'created_at': _store.now,
      }, otherwise: 'on conflict do nothing');

  void remove(String id) => _store.run('delete from card where id = ?', [id]);

  /// A finished lesson puts its new words into the library.
  void addWordsOf(String enrolment, CourseLesson lesson) {
    for (final id in {for (final a in lesson.activities) ...a.items}) {
      final item = _course.items[id]!;
      final meaning = item.detail['meaning'];
      if (item.kind == 'word' && meaning != null) {
        save(enrolment, item.name, meaning, 'lesson', item: id);
      }
    }
  }
}
