import 'dart:math';

import 'gateway.dart';
import 'store.dart';
import 'tongue.dart';

String _prompt(String language) =>
    'You check $language sentences written by learners.\n'
    'For each sentence, return it with only its definite mistakes in spelling, grammar and word '
    'choice corrected.\n'
    'Change as few words as possible. Never improve style, never rephrase, never change the '
    'meaning.\n'
    'If a sentence is acceptable $language, return it exactly as it is. Most teachers must agree that '
    'what you change is wrong.\n'
    'Keep the spaces between words and punctuation as they are.\n'
    'Set sure to false if another reading would make the sentence correct, or if you are guessing '
    'what the learner meant.';
const Row _schema = {
  'type': 'object',
  'additionalProperties': false,
  'required': ['sentences'],
  'properties': {
    'sentences': {
      'type': 'array',
      'items': {
        'type': 'object',
        'additionalProperties': false,
        'required': ['id', 'corrected', 'sure'],
        'properties': {
          'id': {'type': 'integer'},
          'corrected': {'type': 'string'},
          'sure': {'type': 'boolean'},
        },
      },
    },
  },
};

/// How many models must make the same change before it is shown.
const agree = 3;

typedef Edit = (int start, int end, String text);

/// One piece of the better sentence. A changed piece also says what was there before.
typedef Part = Row;

List<String> _split(String text, Tongue tongue) => [
  for (final m in tongue.word.allMatches(text)) m[0]!,
];

/// Words only: spacing and punctuation are not checked.
///
/// Swiss "ss" for "ß" is not a mistake, and neither is the case of the first word.
List<String> words(String sentence, Tongue tongue) {
  final found = _split(sentence.replaceAll('ß', 'ss').replaceAll('’', "'"), tongue);
  if (found.isNotEmpty) found[0] = found[0].toLowerCase();
  return found;
}

List<String> sentences(String text) => [
  for (final m in RegExp(r'[^.!?。！？؟।\n]+[.!?。！？؟।]*').allMatches(text))
    if (_letter.hasMatch(m[0]!)) m[0]!.trim(),
];

final _letter = RegExp(r'[\p{L}\p{N}]', unicode: true);

/// Blocks of equal words, as Python's difflib finds them, because the server compares with that.
List<(int, int, int)> _equal(List<String> a, List<String> b) {
  final found = <(int, int, int)>[];
  void search(int aLow, int aHigh, int bLow, int bHigh) {
    var (bestA, bestB, size) = (aLow, bLow, 0);
    var lengths = <int, int>{};
    for (var i = aLow; i < aHigh; i++) {
      final next = <int, int>{};
      for (var j = bLow; j < bHigh; j++) {
        if (a[i] != b[j]) continue;
        final k = next[j] = (lengths[j - 1] ?? 0) + 1;
        if (k > size) (bestA, bestB, size) = (i - k + 1, j - k + 1, k);
      }
      lengths = next;
    }
    if (size == 0) return;
    search(aLow, bestA, bLow, bestB);
    found.add((bestA, bestB, size));
    search(bestA + size, aHigh, bestB + size, bHigh);
  }

  search(0, a.length, 0, b.length);
  return found;
}

/// The stretches where two sentences differ: from and to in each.
List<(int, int, int, int)> _differences(List<String> a, List<String> b) {
  final out = <(int, int, int, int)>[];
  var (i, j) = (0, 0);
  for (final (x, y, size) in [..._equal(a, b), (a.length, b.length, 0)]) {
    if (i < x || j < y) out.add((i, x, j, y));
    (i, j) = (x + size, y + size);
  }
  return out;
}

Set<Edit> edits(String before, String after, Tongue tongue) {
  final a = words(before, tongue), b = words(after, tongue);
  return {
    for (final (i1, i2, j1, j2) in _differences(a, b))
      if (i2 - i1 == j2 - j1)
        for (var n = 0; n < i2 - i1; n++) (i1 + n, i1 + n + 1, b[j1 + n])
      else
        (i1, i2, b.sublist(j1, j2).join(tongue.joined ? '' : ' ')),
  };
}

/// For each sentence the parts to show, or none where nothing certain was found.
///
/// Null means that too few models could answer, so nothing is known. Where only two models make a
/// change, the sentence is added to [doubtful] and may be shown as a question, never as a fact.
/// Models are asked one after another, and not about sentences that two of them left alone, which
/// saves many of the free requests.
Future<List<List<Part>>?> find(
  Gateway gateway,
  Tongue tongue,
  List<String> texts, {
  required Set<int> doubtful,
  Duration patience = Duration.zero,
}) async {
  final left = {for (final (i, text) in texts.indexed) i: text};
  final made = {for (final i in left.keys) i: <Set<Edit>>[]};
  // Comparing ignores "ß", so the written form is kept to show it.
  final written = <String, String>{};
  var asked = 0;
  // The last in the list are asked first: the first one is also needed for talking.
  for (final provider in gateway.talkers.reversed) {
    if (asked == agree || left.isEmpty) break;
    final Map<int, String> answers;
    try {
      final reply = await gateway.chat(
        'correct',
        [
          {'role': 'system', 'content': _prompt(tongue.name)},
          {
            'role': 'user',
            'content': [for (final e in left.entries) '${e.key}: ${e.value}'].join('\n'),
          },
        ],
        schema: _schema,
        most: 3000,
        only: provider.name,
        patience: patience,
      );
      answers = {
        for (final s in reply.data['sentences'])
          if (left.containsKey(s['id'])) s['id'] as int: s['corrected'] as String,
      };
    } on AiUnavailable {
      continue;
    }
    asked++;
    for (final sentence in answers.values) {
      for (final word in _split(sentence, tongue).where((w) => w.contains('ß'))) {
        written[word.replaceAll('ß', 'ss')] = word;
      }
    }
    for (final i in [...left.keys]) {
      made[i]!.add(answers[i] == null ? {} : edits(texts[i], answers[i]!, tongue));
      if (asked == 2 && made[i]!.every((e) => e.isEmpty)) left.remove(i);
    }
  }
  if (asked < agree && left.keys.any((i) => made[i]!.every((e) => e.isNotEmpty))) return null;
  final agreed = {for (final i in left.keys) i: _shared(made[i]!)};
  for (final i in [...left.keys]) {
    if (agreed[i]!.isNotEmpty) continue;
    agreed[i] = _pair(made[i]!);
    agreed[i]!.isEmpty ? left.remove(i) : doubtful.add(i);
  }
  return [
    for (final (i, text) in texts.indexed)
      if (left.containsKey(i))
        parts(text, tongue, {
          for (final (start, end, word) in agreed[i]!)
            (start, end, word.replaceAllMapped(tongue.word, (m) => written[m[0]] ?? m[0]!)),
        })
      else
        [],
  ];
}

/// The changes that every model made.
Set<Edit> _shared(List<Set<Edit>> made) => made.reduce((a, b) => a.intersection(b));

/// The most changes that any two models share.
Set<Edit> _pair(List<Set<Edit>> made) {
  var best = <Edit>{};
  for (var a = 0; a < made.length; a++) {
    for (var b = a + 1; b < made.length; b++) {
      final both = made[a].intersection(made[b]);
      if (both.length > best.length) best = both;
    }
  }
  return best;
}

String _capital(String text) => text.isEmpty ? text : text[0].toUpperCase() + text.substring(1);
String _small(String text) => text.isEmpty ? text : text[0].toLowerCase() + text.substring(1);
bool _startsBig(String text) =>
    text.isNotEmpty && text[0] == text[0].toUpperCase() && text[0] != text[0].toLowerCase();

/// The better sentence in pieces.
List<Part> parts(String sentence, Tongue tongue, Set<Edit> changes) {
  final spans = tongue.word.allMatches(sentence).toList();
  final ordered = changes.toList()
    ..sort((a, b) {
      if (a.$1 != b.$1) return a.$1.compareTo(b.$1);
      return a.$2 != b.$2 ? a.$2.compareTo(b.$2) : a.$3.compareTo(b.$3);
    });
  final out = <Part>[];
  var at = 0;
  for (var (start, end, text) in ordered) {
    final begin = start < spans.length
        ? spans[start].start
        : sentence.replaceFirst(RegExp(r'[ .?!。？！؟।]+$'), '').length;
    final stop = end > start ? spans[end - 1].end : begin;
    final was = sentence.substring(begin, stop);
    if (_startsBig(was) && start == 0) text = _capital(text);
    if (begin > at) out.add({'text': sentence.substring(at, begin)});
    if (was.isEmpty && text.isNotEmpty && !tongue.joined) {
      text = start < spans.length ? '$text ' : ' $text';
    }
    out.add({'text': text, 'was': was});
    at = stop;
  }
  if (at < sentence.length) out.add({'text': sentence.substring(at)});
  final first = ordered.isEmpty ? 1 : ordered.first.$1;
  if (first == 0 && !changes.any((c) => c.$1 == 0 && c.$2 > 0)) {
    // A word was put in front, so the old first word is now inside the sentence.
    out[1]['text'] = _small(out[1]['text']);
  }
  for (var n = 1; n + 1 < out.length; n++) {
    // A removed word leaves no double space.
    if (out[n]['text'] == '') out[n + 1]['text'] = (out[n + 1]['text'] as String).trimLeft();
  }
  if (first == 0 && _startsBig(sentence)) {
    // A sentence still starts with a capital.
    final lead = out.where((p) => (p['text'] as String).trim().isNotEmpty).firstOrNull;
    lead?['text'] = _capital(lead['text']);
  }
  return out;
}

/// A mistake in speech counts only if a second recogniser also heard the wrong words.
bool heardTwice(List<Part> changes, String second, Tongue tongue) {
  final known = {for (final w in _split(second, tongue)) w.toLowerCase()};
  return changes.every(
    (p) =>
        _split((p['was'] as String?) ?? '', tongue).every((w) => known.contains(w.toLowerCase())),
  );
}

const _articles = {'der', 'die', 'das', 'den', 'dem', 'des'};
const _endings = {
  '', 'e', 'n', 'r', 's', 'm', 't', 'en', 'er', 'es', 'em', 'et', 'st', 'est', 'ern', //
};

/// Two forms of one word, such as ein and einen, or wohnen and wohnt.
bool _sameFamily(String one, String other) {
  var (a, b) = (one.toLowerCase(), other.toLowerCase());
  if (a.length > b.length) (a, b) = (b, a);
  if (_articles.contains(a) && _articles.contains(b)) return true;
  if (b == '${a}e') return false; // "ich hab" for "ich habe" is normal in speech
  var stem = 0;
  while (stem < min(a.length, b.length) && a[stem] == b[stem]) {
    stem++;
  }
  return stem >= 2 && _endings.contains(a.substring(stem)) && _endings.contains(b.substring(stem));
}

/// The sentence with the endings that the literal recogniser heard, or null if none differ.
///
/// The usual recogniser writes "einen Bruder" for a learner who said "ein Bruder". Only a different
/// form of the same word counts, because other differences are mishearings. The endings are those
/// of German, and so is the literal recogniser.
String? asSaid(String repaired, String literal, Tongue tongue) {
  if (tongue.code != 'de') return null;
  final spans = tongue.word.allMatches(repaired).toList();
  final ours = _split(repaired, tongue), theirs = _split(literal, tongue);
  List<String> plain(List<String> side) => [
    for (final w in side) w.replaceAll('ß', 'ss').toLowerCase(),
  ];
  String? out;
  for (final (i1, i2, j1, j2) in _differences(plain(ours), plain(theirs)).reversed) {
    if (i2 - i1 != j2 - j1) continue;
    for (var n = i2 - i1 - 1; n >= 0; n--) {
      final mine = ours[i1 + n];
      var heard = theirs[j1 + n];
      if (!_sameFamily(mine, heard)) continue;
      if (_startsBig(mine)) heard = _capital(heard);
      final span = spans[i1 + n];
      out = (out ?? repaired).replaceRange(span.start, span.end, heard);
    }
  }
  return out;
}

/// Whether every correction only restores what the usual recogniser had written.
bool repairs(List<Part> found, String repaired, Tongue tongue) =>
    '${words([for (final p in found) p['text']].join(), tongue)}' == '${words(repaired, tongue)}';
