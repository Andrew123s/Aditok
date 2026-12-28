import 'store.dart';
import 'tongue.dart';

/// How much one answer proves, by kind of exercise.
const _weight = {
  'choose': 0.3,
  'hear': 0.3,
  'picture': 0.3,
  'read': 0.3,
  'sign': 0.3,
  'listen': 0.3,
  'build': 0.6,
  'dictate': 0.6,
  'type': 0.6,
};

double weightOf(String kind, {required bool helped}) =>
    helped ? _weight[kind]! / 2 : _weight[kind]!;

typedef Mark = ({String outcome, String message});

bool same(List<Object?> a, List<Object?> b) =>
    a.length == b.length && Iterable<int>.generate(a.length).every((i) => a[i] == b[i]);

List<int> _different(List<String> a, List<String> b) => [
  for (var i = 0; i < a.length && i < b.length; i++)
    if (a[i] != b[i]) i,
];

/// Marks an answer by rules. No AI is involved.
Mark mark(String kind, Row body, List<String> answer, Tongue tongue) {
  final right = (body['answer'] as List).cast<String>();
  if (same(answer, right)) return (outcome: 'correct', message: body['praise']);
  if (kind == 'type' || kind == 'dictate') {
    return _markTyped(body, answer.join(' '), right[0], tongue);
  }
  if (kind != 'build') {
    return (outcome: body['gap'] != null ? 'form' : 'wrong', message: body['hint']);
  }
  if (answer.length == right.length && same(_different(answer, right), [body['focus']])) {
    return (outcome: 'form', message: body['hint']);
  }
  return (outcome: 'order', message: body['order_hint']);
}

String _bare(String text) => text.replaceAll(RegExp(r'^[ .?!。？！؟।¿¡]+|[ .?!。？！؟।]+$'), '');

/// Whether only accents, spaces or another way of writing separate an answer from the right one.
bool _soundsRight(String answer, String right, String spelled, Tongue tongue) {
  String close(String text) => Tongue.bare(tongue.plain(text).join());
  if (close(answer) == close(right)) return true;
  if (spelled.isEmpty) return false;
  if (tongue.code == 'ja') return soundOf(answer) == soundOf(spelled);
  String latin(String text) =>
      Tongue.bare(text.toLowerCase())
          .replaceAll('v', 'u')
          .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');
  return latin(answer) == latin(spelled);
}

Mark _markTyped(Row body, String answer, String right, Tongue tongue) {
  final given = tongue.plain(answer), wanted = tongue.plain(right);
  if (given.isNotEmpty &&
      (same(given, wanted) ||
          tongue.code != 'de' && _soundsRight(answer, right, body['spelled'] ?? '', tongue))) {
    final shown = _bare(answer) == _bare(right) ? '' : ' It is written: $right';
    return (outcome: 'correct', message: '${body['praise']}$shown');
  }
  if (tongue.joined) return _markSigns(body, given, wanted, tongue);
  final different = _different(given, wanted);
  if (given.length == wanted.length && different.length == 1) {
    final place = different.single;
    if (place == body['focus']) return (outcome: 'form', message: body['hint']);
    final typed = answer.trim().split(RegExp(r'[\s/–—-]+'));
    // A word such as "geht's" counts as two, so the place can lie behind the last typed word.
    final word = typed[place < typed.length ? place : typed.length - 1];
    return (outcome: 'wrong', message: 'Almost. Look at word ${place + 1} again: $word');
  }
  if (same([...given]..sort(), [...wanted]..sort())) {
    return (
      outcome: 'order',
      message: 'All the words are right. Start with ${right.split(' ').first}.',
    );
  }
  return (
    outcome: 'wrong',
    message: 'Not yet. The sentence has ${wanted.length} words. ${body['hint']}',
  );
}

/// Without spaces there are no words to point at, so this points at signs.
Mark _markSigns(Row body, List<String> given, List<String> wanted, Tongue tongue) {
  final gap = body['gap'] as Row?;
  if (gap != null) {
    final before = tongue.plain(gap['before']), after = tongue.plain(gap['after']);
    final long = given.length >= before.length + after.length;
    if (long &&
        same(given.sublist(0, before.length), before) &&
        same(given.sublist(given.length - after.length), after)) {
      return (outcome: 'form', message: body['hint']);
    }
  }
  final different = _different(given, wanted);
  if (given.length == wanted.length && different.length == 1) {
    final place = different.single;
    return (outcome: 'wrong', message: 'Almost. Look at sign ${place + 1} again: ${given[place]}');
  }
  if (same([...given]..sort(), [...wanted]..sort())) {
    return (outcome: 'order', message: 'All the signs are right. Start with ${wanted.first}.');
  }
  return (
    outcome: 'wrong',
    message: 'Not yet. The sentence has ${wanted.length} signs. ${body['hint']}',
  );
}
