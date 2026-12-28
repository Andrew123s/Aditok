import 'package:material_ui/material_ui.dart';

/// The colours in docs/DESIGN_SYSTEM.md. Widgets read them from here and hold none of their own.
class Palette extends ThemeExtension<Palette> {
  const Palette({
    required this.paper,
    required this.card,
    required this.ink,
    required this.muted,
    required this.cobalt,
    required this.cobaltText,
    required this.vermilionText,
    required this.tealText,
    required this.sky,
    required this.rose,
    required this.mint,
    required this.lilac,
    required this.shadow,
    required this.dash,
  });

  static const light = Palette(
    paper: Color(0xFFF4EFE4),
    card: Color(0xFFFFFDF7),
    ink: Color(0xFF171410),
    muted: Color(0xFF6B6257),
    cobalt: Color(0xFF223FD6),
    cobaltText: Color(0xFF223FD6),
    vermilionText: Color(0xFFC93A12),
    tealText: Color(0xFF0C7A66),
    sky: Color(0xFFBCD3F7),
    rose: Color(0xFFF2C4BC),
    mint: Color(0xFFBFE3D2),
    lilac: Color(0xFFCFC4F5),
    shadow: Color(0xFF171410),
    dash: Color(0xFFC9C0AE),
  );

  static const dark = Palette(
    paper: Color(0xFF171512),
    card: Color(0xFF24211C),
    ink: Color(0xFFF4EFE4),
    muted: Color(0xFFB8AE9F),
    cobalt: Color(0xFF3550E6),
    cobaltText: Color(0xFF9DB0FF),
    vermilionText: Color(0xFFFF8A66),
    tealText: Color(0xFF6FD0B8),
    sky: Color(0xFF2A3A57),
    rose: Color(0xFF5A2E27),
    mint: Color(0xFF24483B),
    lilac: Color(0xFF3F3861),
    shadow: Color(0xFF5A5248),
    dash: Color(0xFF4A443B),
  );

  /// The same in both modes.
  static const cream = Color(0xFFFFFDF7);
  static const vermilion = Color(0xFFC93A12);
  static const ochre = Color(0xFFF0B400);
  static const teal = Color(0xFF0C7A66);
  static const onOchre = Color(0xFF171410);

  final Color paper, card, ink, muted, cobalt, cobaltText, vermilionText, tealText;
  final Color sky, rose, mint, lilac, shadow, dash;

  static Palette of(BuildContext context) => Theme.of(context).extension<Palette>()!;

  @override
  Palette copyWith() => this;

  @override
  Palette lerp(Palette? other, double t) => t < 0.5 ? this : other ?? this;
}

/// Headlines and sentences of the language that is learned.
TextStyle display(double size, {Color? color, bool italic = false}) => TextStyle(
  fontFamily: 'Fraunces',
  fontWeight: FontWeight.w900,
  fontVariations: [FontVariation.opticalSize(size.clamp(9, 144).toDouble())],
  fontStyle: italic ? FontStyle.italic : FontStyle.normal,
  fontSize: size,
  height: 1.12,
  letterSpacing: size * -0.015,
  color: color,
);

const sounds = TextStyle(fontFamily: 'IBM Plex Mono', fontSize: 15);

ThemeData aditokTheme(Brightness brightness) {
  final p = brightness == Brightness.light ? Palette.light : Palette.dark;
  TextStyle text(double size, [FontWeight weight = FontWeight.w400]) =>
      TextStyle(fontSize: size, fontWeight: weight, height: 1.45, color: p.ink);
  return ThemeData(
    brightness: brightness,
    fontFamily: 'Archivo',
    scaffoldBackgroundColor: p.card,
    splashFactory: NoSplash.splashFactory,
    colorScheme: ColorScheme.fromSeed(
      seedColor: p.cobalt,
      brightness: brightness,
      primary: p.cobalt,
      onPrimary: Palette.cream,
      surface: p.card,
      onSurface: p.ink,
      error: p.vermilionText,
    ),
    textTheme: TextTheme(
      bodyLarge: text(16),
      bodyMedium: text(16),
      bodySmall: text(14).copyWith(color: p.muted),
      titleMedium: text(16, FontWeight.w700),
      labelSmall: text(12, FontWeight.w700),
    ),
    extensions: [p],
  );
}
