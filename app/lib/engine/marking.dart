import 'store.dart';

/// How much one answer proves, by kind of exercise.
const _weight = {
  'choose': 0.3,
  'hear': 0.3,
  'picture': 0.3,
  'read': 0.3,
  'listen': 0.3,
  'build': 0.6,
  'dictate': 0.6,
  'type': 0.6,
};

double weightOf(String kind, {required bool helped}) =>
    helped ? _weight[kind]! / 2 : _weight[kind]!;

typedef Mark = ({String outcome, String message});

final _word = RegExp(r'[\p{L}\p{N}_]+', unicode: true);

/// Words only, so punctuation, capitals and keyboards without umlauts cost nothing.
List<String> _plain(String text) {
  var plain = text.toLowerCase();
  for (final (a, b) in [('ä', 'ae'), ('ö', 'oe'), ('ü', 'ue'), ('ß', 'ss')]) {
    plain = plain.replaceAll(a, b);
  }
  return [for (final m in _word.allMatches(plain)) m[0]!];
}

bool same(List<Object?> a, List<Object?> b) =>
    a.length == b.length && Iterable<int>.generate(a.length).every((i) => a[i] == b[i]);

List<int> _different(List<String> a, List<String> b) => [
  for (var i = 0; i < a.length && i < b.length; i++)
    if (a[i] != b[i]) i,
];

/// Marks an answer by rules. No AI is involved.
Mark mark(String kind, Row body, List<String> answer) {
  final right = (body['answer'] as List).cast<String>();
  if (same(answer, right)) return (outcome: 'correct', message: body['praise']);
  if (kind == 'type' || kind == 'dictate') return _markTyped(body, answer.join(' '), right[0]);
  if (kind != 'build') {
    return (outcome: body['gap'] != null ? 'form' : 'wrong', message: body['hint']);
  }
  if (answer.length == right.length && same(_different(answer, right), [body['focus']])) {
    return (outcome: 'form', message: body['hint']);
  }
  return (outcome: 'order', message: body['order_hint']);
}

String _bare(String text) => text.replaceAll(RegExp(r'^[ .?!]+|[ .?!]+$'), '');

Mark _markTyped(Row body, String answer, String right) {
  final given = _plain(answer), wanted = _plain(right);
  if (same(given, wanted)) {
    final shown = _bare(answer) == _bare(right) ? '' : ' It is written: $right';
    return (outcome: 'correct', message: '${body['praise']}$shown');
  }
  final different = _different(given, wanted);
  if (given.length == wanted.length && different.length == 1) {
    final place = different.single;
    if (place == body['focus']) return (outcome: 'form', message: body['hint']);
    final typed = answer.trim().split(RegExp(r'\s+'));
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
