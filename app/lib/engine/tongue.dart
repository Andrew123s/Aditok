/// Signs of scripts that are written without spaces between words.
const _joined = r'\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}ー々';

const _simple = {
  'a': 'áàâäãåāăą',
  'c': 'çćč',
  'd': 'ďḍ',
  'e': 'éèêëēěę',
  'g': 'ğ',
  'h': 'ḥ',
  'i': 'íìîïīıǐ',
  'n': 'ñňńṇ',
  'o': 'óòôöõōőǒø',
  'r': 'řṛṭ',
  's': 'şšśṣ',
  't': 'ťṭţ',
  'u': 'úùûüūůűǔǖǘǚǜ',
  'y': 'ýÿ',
  'z': 'žźżẓ',
  'ae': 'æ',
  'oe': 'œ',
  'ss': 'ß',
  'е': 'ё',
  'ا': 'أإآٱ',
  'ي': 'ى',
  'ه': 'ة',
  'ं': 'ँ',
  '': 'ـ़ʿʾʼ',
};
final _simpler = {
  for (final MapEntry(:key, :value) in _simple.entries)
    for (final sign in value.runes) String.fromCharCode(sign): key,
  'ṭ': 't',
  'ǎ': 'a',
};

/// Accents typed as signs of their own, and the short vowels of Arabic.
final _loose = RegExp('[\u0300-\u036f\u064b-\u0655\u0670]');

/// How a language is written, as far as marking and corrections need to know.
class Tongue {
  Tongue(this.code, this.name);

  final String code, name;

  /// Whether words follow each other without spaces.
  late final joined = code == 'ja' || code == 'zh';

  /// What the app counts in this language.
  String get unit => joined ? 'signs' : 'words';

  /// A word, or one sign where there are no spaces.
  late final word = RegExp(
    '[$_joined]|(?:(?![$_joined])[\\p{L}\\p{N}\\p{M}_])+'
    "(?:[-'’/](?:(?![$_joined])[\\p{L}\\p{N}\\p{M}_])+)*",
    unicode: true,
  );

  static final _signs = RegExp(r'[^\p{L}\p{N}\p{M}_]+', unicode: true);
  static final _germanWord = RegExp(r'[\p{L}\p{N}_]+', unicode: true);

  String small(String text) => code == 'tr'
      ? text.replaceAll('I', 'ı').replaceAll('İ', 'i').toLowerCase()
      : text.toLowerCase();

  /// The parts that count when an answer is compared: no punctuation and no capitals.
  List<String> plain(String text) {
    if (code == 'de') {
      // Keyboards without umlauts cost nothing.
      var plain = text.toLowerCase();
      for (final (a, b) in [('ä', 'ae'), ('ö', 'oe'), ('ü', 'ue'), ('ß', 'ss')]) {
        plain = plain.replaceAll(a, b);
      }
      return [for (final m in _germanWord.allMatches(plain)) m[0]!];
    }
    if (joined) {
      return [
        for (final sign in _narrow(small(text)).replaceAll(_signs, '').runes)
          String.fromCharCode(sign),
      ];
    }
    return [
      for (final piece in small(text).split(RegExp(r'[\s/–—-]+')))
        if (piece.replaceAll(_signs, '') case final word when word.isNotEmpty) word,
    ];
  }

  /// Without accents and other small signs that a keyboard may not have.
  static String bare(String text) => [
    for (final sign in text.replaceAll(_loose, '').runes)
      _simpler[String.fromCharCode(sign)] ?? String.fromCharCode(sign),
  ].join();

  /// Letters and digits typed in the wide form of East Asian keyboards.
  static String _narrow(String text) => String.fromCharCodes([
    for (final sign in text.runes) sign >= 0xff01 && sign <= 0xff5e ? sign - 0xfee0 : sign,
  ]);
}

const _kana = {
  'きゃ': 'kya', 'きゅ': 'kyu', 'きょ': 'kyo', 'しゃ': 'sha', 'しゅ': 'shu', 'しょ': 'sho', //
  'ちゃ': 'cha', 'ちゅ': 'chu', 'ちょ': 'cho', 'にゃ': 'nya', 'にゅ': 'nyu', 'にょ': 'nyo',
  'ひゃ': 'hya', 'ひゅ': 'hyu', 'ひょ': 'hyo', 'みゃ': 'mya', 'みゅ': 'myu', 'みょ': 'myo',
  'りゃ': 'rya', 'りゅ': 'ryu', 'りょ': 'ryo', 'ぎゃ': 'gya', 'ぎゅ': 'gyu', 'ぎょ': 'gyo',
  'じゃ': 'ja', 'じゅ': 'ju', 'じょ': 'jo', 'びゃ': 'bya', 'びゅ': 'byu', 'びょ': 'byo',
  'ぴゃ': 'pya', 'ぴゅ': 'pyu', 'ぴょ': 'pyo', 'ふぁ': 'fa', 'ふぃ': 'fi', 'ふぇ': 'fe',
  'ふぉ': 'fo', 'てぃ': 'ti', 'でぃ': 'di', 'うぃ': 'wi', 'うぇ': 'we', 'うぉ': 'wo',
  'しぇ': 'she', 'じぇ': 'je', 'ちぇ': 'che',
  'あ': 'a', 'い': 'i', 'う': 'u', 'え': 'e', 'お': 'o', 'か': 'ka', 'き': 'ki', 'く': 'ku',
  'け': 'ke', 'こ': 'ko', 'さ': 'sa', 'し': 'shi', 'す': 'su', 'せ': 'se', 'そ': 'so', 'た': 'ta',
  'ち': 'chi', 'つ': 'tsu', 'て': 'te', 'と': 'to', 'な': 'na', 'に': 'ni', 'ぬ': 'nu', 'ね': 'ne',
  'の': 'no', 'は': 'ha', 'ひ': 'hi', 'ふ': 'fu', 'へ': 'he', 'ほ': 'ho', 'ま': 'ma', 'み': 'mi',
  'む': 'mu', 'め': 'me', 'も': 'mo', 'や': 'ya', 'ゆ': 'yu', 'よ': 'yo', 'ら': 'ra', 'り': 'ri',
  'る': 'ru', 'れ': 're', 'ろ': 'ro', 'わ': 'wa', 'を': 'o', 'ん': 'n', 'が': 'ga', 'ぎ': 'gi',
  'ぐ': 'gu', 'げ': 'ge', 'ご': 'go', 'ざ': 'za', 'じ': 'ji', 'ず': 'zu', 'ぜ': 'ze', 'ぞ': 'zo',
  'だ': 'da', 'ぢ': 'ji', 'づ': 'zu', 'で': 'de', 'ど': 'do', 'ば': 'ba', 'び': 'bi', 'ぶ': 'bu',
  'べ': 'be', 'ぼ': 'bo', 'ぱ': 'pa', 'ぴ': 'pi', 'ぷ': 'pu', 'ぺ': 'pe', 'ぽ': 'po', 'ゔ': 'vu',
  'ー': '',
};
final _oneKana = RegExp(
  '${(_kana.keys.toList()..sort((a, b) => b.length - a.length)).join('|')}|っ',
);

/// How a Japanese answer sounds, if it is written in sound signs or Latin letters only. Long and
/// short vowels are the same here, and so are は and わ, because は is read both ways.
String soundOf(String text) {
  final hiragana = String.fromCharCodes([
    for (final sign in text.runes) sign >= 0x30a1 && sign <= 0x30f4 ? sign - 0x60 : sign,
  ]);
  return Tongue.bare(hiragana.replaceAllMapped(_oneKana, (m) => _kana[m[0]] ?? '').toLowerCase())
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '')
      .replaceAll('ha', 'wa')
      .replaceAll('he', 'e')
      .replaceAll('wo', 'o')
      .replaceAll('ou', 'o')
      .replaceAllMapped(RegExp(r'([a-z])\1+'), (m) => m[1]!);
}
