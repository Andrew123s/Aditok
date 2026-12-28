import 'package:material_ui/material_ui.dart';

import 'api.dart';

/// The course in use, for everything below it that shows words of its language.
class Speaking extends InheritedWidget {
  const Speaking({super.key, required this.study, required super.child});

  final Study study;

  static Study of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<Speaking>()!.study;

  @override
  bool updateShouldNotify(Speaking old) => study != old.study;
}

/// What the screens need to know to show a language.
extension Script on Study {
  Locale get locale => localeOf(code);
  TextDirection get direction => code == 'ar' ? TextDirection.rtl : TextDirection.ltr;

  /// Words follow each other without spaces.
  bool get joined => code == 'ja' || code == 'zh';

  /// Scripts with signs above and below the line need more room, and joined letters no squeezing.
  TextStyle? fit(TextStyle? style) => switch (code) {
    'ar' || 'hi' => (style ?? const TextStyle()).copyWith(letterSpacing: 0, height: 1.5),
    'ja' || 'zh' || 'ko' => (style ?? const TextStyle()).copyWith(letterSpacing: 0, height: 1.3),
    _ => style,
  };
}

/// The way a line runs that can be in English or in the language that is learned. An Arabic one read
/// from the left has its full stop at the wrong end.
TextDirection directionOf(String text) =>
    RegExp(r'^\P{L}*[\u0600-\u06ff]', unicode: true).hasMatch(text)
    ? TextDirection.rtl
    : TextDirection.ltr;

/// Chinese and Japanese share signs that they draw differently, so the script is named.
Locale localeOf(String code) =>
    code == 'zh' ? const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans') : Locale(code);

/// Words of the language that is learned.
class Spoken extends StatelessWidget {
  const Spoken(this.text, {super.key, this.textKey, this.style});

  final String text;
  final TextStyle? style;

  /// Finds the text itself, to know what was tapped in it.
  final Key? textKey;

  @override
  Widget build(BuildContext context) {
    final study = Speaking.of(context);
    return Text(
      text,
      key: textKey,
      locale: study.locale,
      textDirection: study.direction,
      style: study.fit(style),
    );
  }
}
