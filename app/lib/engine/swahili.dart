const _sounds = {
  "ng'": 'ŋ',
  'nj': 'ɲɟ',
  'jw': 'ɟu',
  'ng’': 'ŋ',
  'ng': 'ŋɡ',
  'nk': 'ŋk',
  'nyw': 'ɲu',
  'ny': 'ɲ',
  'sh': 'ʃ',
  'ch': 'tʃ',
  'th': 'θ',
  'dh': 'ð',
  'gh': 'ɣ', //
  'kh': 'x', 'j': 'ɟ', 'y': 'j', 'g': 'ɡ', 'c': 'k', 'q': 'k', 'x': 'ks',
};
final _pieces = RegExp("${_sounds.keys.join('|')}|[a-z]");
final _word = RegExp("[a-z'’]+");

const _digits = [
  'sifuri', 'moja', 'mbili', 'tatu', 'nne', 'tano', 'sita', 'saba', 'nane', 'tisa', 'kumi', //
];
const _tens = [
  '', 'kumi', 'ishirini', 'thelathini', 'arobaini', 'hamsini', 'sitini', 'sabini', 'themanini', //
  'tisini',
];

/// A number in Swahili words, for the voice.
String swahiliNumber(int n) {
  String and(String big, int rest) => rest == 0 ? big : '$big na ${swahiliNumber(rest)}';
  return switch (n) {
    <= 10 => _digits[n],
    < 100 => and(_tens[n ~/ 10], n % 10),
    < 1000 => and('mia ${swahiliNumber(n ~/ 100)}', n % 100),
    < 1000000 => and('elfu ${swahiliNumber(n ~/ 1000)}', n % 1000),
    _ => [for (final digit in '$n'.split('')) _digits[int.parse(digit)]].join(' '),
  };
}

/// How a Swahili sentence sounds, in the signs that its voice was trained with. Swahili is written
/// as it is spoken, and the last vowel but one is stressed.
String swahiliSounds(String text) => text
    .replaceAllMapped(RegExp(r'\d+'), (m) => swahiliNumber(int.parse(m[0]!)))
    .toLowerCase()
    .replaceAllMapped(_word, (word) {
      final sounds = [for (final m in _pieces.allMatches(word[0]!)) _sounds[m[0]] ?? m[0]!];
      final vowels = [
        for (final (n, s) in sounds.indexed)
          if ('aeiou'.contains(s)) n,
      ];
      if (vowels.length > 1) sounds.insert(vowels[vowels.length - 2], 'ˈ');
      return sounds.join();
    });
