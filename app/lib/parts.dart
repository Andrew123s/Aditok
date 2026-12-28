import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import 'language.dart';
import 'theme.dart';

/// A headline with one word in italic and colour.
class Headline extends StatelessWidget {
  const Headline(this.before, this.accent, this.after, {super.key, this.size = 34, this.color});

  final String before, accent, after;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final scale = MediaQuery.textScalerOf(context).scale(size) / size;
    // Narrow screens are the only ones where a word can be too long, and there
    // the text is as wide as the screen less a margin of 20 on each side.
    final room = MediaQuery.sizeOf(context).width - 40;
    final shown = _fit(size * scale.clamp(1, 1.3), room);
    return Semantics(
      header: true,
      child: Text.rich(
        textScaler: TextScaler.noScaling,
        TextSpan(
          style: display(shown, color: p.ink),
          children: [
            TextSpan(text: before),
            TextSpan(
              text: accent,
              style: display(shown, color: color ?? p.cobaltText, italic: true),
            ),
            TextSpan(text: after),
          ],
        ),
      ),
    );
  }

  /// The largest size, up to [wanted], at which no word is split across lines.
  double _fit(double wanted, double width) {
    var widest = 0.0;
    for (final word in '$before$accent$after'.split(' ')) {
      final painter = TextPainter(
        text: TextSpan(text: word, style: display(wanted)),
        textDirection: TextDirection.ltr,
      )..layout();
      if (painter.width > widest) widest = painter.width;
      painter.dispose();
    }
    // One pixel in fifty is left for the italic, which can be a little wider.
    final room = width * .98;
    return widest <= room ? wanted : wanted * room / widest;
  }
}

/// A box with an ink outline. The hard shadow is for the one main thing on a screen.
class Panel extends StatelessWidget {
  const Panel({
    super.key,
    required this.child,
    this.color,
    this.raised = false,
    this.padding = const EdgeInsets.all(16),
    this.radius = 18,
  });

  final Widget child;
  final Color? color;
  final bool raised;
  final EdgeInsets padding;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        color: color ?? p.card,
        border: Border.all(color: p.ink, width: 2),
        borderRadius: BorderRadius.circular(radius),
        boxShadow: raised ? [BoxShadow(color: p.shadow, offset: const Offset(5, 5))] : null,
      ),
      child: child,
    );
  }
}

enum ButtonLook { speak, learn, onCobalt, plain }

/// The one button of the app. It works with touch, mouse and keyboard.
class AditokButton extends StatelessWidget {
  const AditokButton(
    this.label, {
    super.key,
    required this.onPressed,
    this.look = ButtonLook.plain,
    this.busy = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final ButtonLook look;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final (fill, text) = switch (look) {
      ButtonLook.speak => (Palette.vermilion, Palette.cream),
      ButtonLook.learn => (p.cobalt, Palette.cream),
      ButtonLook.onCobalt => (Palette.ochre, Palette.onOchre),
      ButtonLook.plain => (p.card, p.ink),
    };
    final raised = look == ButtonLook.speak || look == ButtonLook.learn;
    return Tappable(
      onTap: busy ? null : onPressed,
      button: true,
      radius: 16,
      child: Container(
        width: double.infinity,
        constraints: const BoxConstraints(minHeight: 52),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: fill,
          border: Border.all(color: p.ink, width: 2),
          borderRadius: BorderRadius.circular(16),
          boxShadow: raised ? [BoxShadow(color: p.shadow, offset: const Offset(4, 4))] : null,
        ),
        child: Text(
          busy ? 'One moment' : label,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: text),
        ),
      ),
    );
  }
}

/// Makes anything pressable, with a visible focus outline and a spoken role.
class Tappable extends StatefulWidget {
  const Tappable({
    super.key,
    required this.child,
    required this.onTap,
    this.button = false,
    this.selected,
    this.toggled,
    this.label,
    this.radius = 14,
  });

  final Widget child;
  final VoidCallback? onTap;
  final bool button;
  final bool? selected, toggled;
  final String? label;
  final double radius;

  @override
  State<Tappable> createState() => _TappableState();
}

class _TappableState extends State<Tappable> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Semantics(
      container: true,
      button: widget.button,
      selected: widget.selected,
      toggled: widget.toggled,
      enabled: widget.onTap != null,
      label: widget.label,
      excludeSemantics: widget.label != null,
      onTap: widget.label != null ? widget.onTap : null,
      child: FocusableActionDetector(
        enabled: widget.onTap != null,
        mouseCursor: widget.onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
        onShowFocusHighlight: (value) => setState(() => _focused = value),
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
        },
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) => widget.onTap?.call()),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            foregroundDecoration: _focused
                ? BoxDecoration(
                    borderRadius: BorderRadius.circular(widget.radius),
                    border: Border.all(
                      color: p.vermilionText,
                      width: 3,
                      strokeAlign: BorderSide.strokeAlignOutside,
                    ),
                  )
                : null,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// A square icon tile.
class IconTile extends StatelessWidget {
  const IconTile(this.icon, {super.key, required this.color, this.iconColor});

  final IconData icon;
  final Color color;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: color,
        border: Border.all(color: p.ink, width: 2),
        borderRadius: BorderRadius.circular(13),
      ),
      child: Icon(
        icon,
        size: 22,
        color: iconColor ?? (color == Palette.ochre ? Palette.onOchre : p.ink),
      ),
    );
  }
}

/// Icon, title, detail and a note on the right.
class IconRow extends StatelessWidget {
  const IconRow({
    super.key,
    required this.tile,
    required this.title,
    this.detail,
    this.detailLocale,
    this.trailing,
    this.onTap,
  });

  final Widget tile;
  final String title;
  final String? detail;
  final Locale? detailLocale;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    // With large text there is no room beside the words, so it goes under them.
    final below = MediaQuery.textScalerOf(context).scale(16) > 22;
    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 2),
      child: Row(
        children: [
          tile,
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: text.titleMedium!.copyWith(height: 1.3)),
                if (detail != null)
                  Text(
                    detail!,
                    locale: detailLocale,
                    textDirection: detailLocale == null ? null : directionOf(detail!),
                    textAlign: TextAlign.left,
                    style: text.bodySmall!.copyWith(height: 1.35),
                  ),
                if (trailing != null && below)
                  Padding(padding: const EdgeInsets.only(top: 6), child: trailing),
              ],
            ),
          ),
          if (trailing != null && !below) ...[const SizedBox(width: 8), trailing!],
        ],
      ),
    );
    return onTap == null ? row : Tappable(onTap: onTap, button: true, child: row);
  }
}

class Pill extends StatelessWidget {
  const Pill(this.label, {super.key, this.color});

  final String label;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      decoration: BoxDecoration(
        color: color ?? p.card,
        border: Border.all(color: p.ink, width: 2),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
    );
  }
}

/// A chip that can be chosen.
class Choice extends StatelessWidget {
  const Choice(this.label, {super.key, required this.chosen, required this.onTap});

  final String label;
  final bool chosen;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Tappable(
      onTap: onTap,
      button: true,
      selected: chosen,
      radius: 23,
      child: Container(
        constraints: const BoxConstraints(minHeight: 46),
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 10),
        decoration: BoxDecoration(
          color: chosen ? p.ink : p.card,
          border: Border.all(color: p.ink, width: 2),
          borderRadius: BorderRadius.circular(23),
        ),
        child: Text(
          label,
          style: TextStyle(fontWeight: FontWeight.w700, color: chosen ? p.card : p.ink),
        ),
      ),
    );
  }
}

/// A word that can be moved or chosen.
class WordTile extends StatelessWidget {
  const WordTile(
    this.word, {
    super.key,
    required this.onTap,
    this.placed = false,
    this.foreign = true,
  });

  final String word;
  final VoidCallback? onTap;
  final bool placed;

  /// Whether it is a word of the language that is learned, and not a meaning.
  final bool foreign;

  static const _style = TextStyle(fontSize: 18, fontWeight: FontWeight.w700);

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Tappable(
      onTap: onTap,
      button: true,
      child: Container(
        constraints: const BoxConstraints(minHeight: 50),
        padding: const EdgeInsets.symmetric(horizontal: 17, vertical: 11),
        decoration: BoxDecoration(
          color: placed ? p.sky : p.card,
          border: Border.all(color: p.ink, width: 2),
          borderRadius: BorderRadius.circular(14),
        ),
        child: foreign ? Spoken(word, style: _style) : Text(word, style: _style),
      ),
    );
  }
}

/// Display type is large already, so it grows less than reading text does.
class DisplayScale extends StatelessWidget {
  const DisplayScale({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      MediaQuery.withClampedTextScaling(maxScaleFactor: 1.3, child: child);
}

/// A sentence with a missing piece drawn as an open line.
class GapSentence extends StatelessWidget {
  const GapSentence({
    super.key,
    required this.before,
    required this.after,
    required this.size,
    required this.color,
    this.filled,
  });

  final String before, after;
  final String? filled;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final study = Speaking.of(context);
    final style = study.fit(display(size, color: color))!;
    // The gap stays on the same line as the letters it belongs to.
    final cut = study.joined ? before.length : before.lastIndexOf(' ') + 1;
    return Semantics(
      container: true,
      label: '$before${filled ?? ', missing part,'}$after',
      excludeSemantics: true,
      child: DisplayScale(
        child: Text.rich(
          TextSpan(
            style: style,
            children: [
              TextSpan(text: before.substring(0, cut)),
              WidgetSpan(
                alignment: PlaceholderAlignment.baseline,
                baseline: TextBaseline.alphabetic,
                // The span is scaled as a whole, so its parts must not scale again.
                child: MediaQuery.withNoTextScaling(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    textDirection: study.direction,
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      if (cut < before.length) Text(before.substring(cut), style: style),
                      Container(
                        constraints: BoxConstraints(minWidth: size * 1.35),
                        decoration: const BoxDecoration(
                          border: Border(bottom: BorderSide(color: Palette.ochre, width: 5)),
                        ),
                        child: Text(filled ?? ' ', textAlign: TextAlign.center, style: style),
                      ),
                    ],
                  ),
                ),
              ),
              TextSpan(text: after),
            ],
          ),
          locale: study.locale,
          textDirection: study.direction,
        ),
      ),
    );
  }
}

class ProgressLine extends StatelessWidget {
  const ProgressLine({super.key, required this.done, required this.total, required this.label});

  final int done, total;
  final String label;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Semantics(
      label: label,
      child: Container(
        height: 16,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: p.card,
          border: Border.all(color: p.ink, width: 2),
          borderRadius: BorderRadius.circular(8),
        ),
        alignment: Alignment.centerLeft,
        child: FractionallySizedBox(
          widthFactor: total == 0 ? 0 : (done / total).clamp(0, 1),
          heightFactor: 1,
          child: ColoredBox(color: p.cobalt),
        ),
      ),
    );
  }
}

/// A two-pixel dashed line between rows.
class DashedLine extends StatelessWidget {
  const DashedLine({super.key});

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size(double.infinity, 2),
    painter: _Dashes(Palette.of(context).dash, null),
  );
}

/// A dashed frame, used where the learner puts something.
class DashedFrame extends StatelessWidget {
  const DashedFrame({super.key, required this.child, this.minHeight = 0});

  final Widget child;
  final double minHeight;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _Dashes(Palette.of(context).ink, 18),
    child: Container(
      width: double.infinity,
      constraints: BoxConstraints(minHeight: minHeight),
      padding: const EdgeInsets.all(14),
      child: child,
    ),
  );
}

class _Dashes extends CustomPainter {
  _Dashes(this.color, this.radius);

  final Color color;
  final double? radius;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    final path = radius == null
        ? (Path()
            ..moveTo(0, 1)
            ..lineTo(size.width, 1))
        : (Path()..addRRect(
            RRect.fromRectAndRadius((Offset.zero & size).deflate(1), Radius.circular(radius! - 1)),
          ));
    for (final metric in path.computeMetrics()) {
      for (var at = 0.0; at < metric.length; at += 10) {
        canvas.drawPath(metric.extractPath(at, math.min(at + 6, metric.length)), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_Dashes old) => old.color != color || old.radius != radius;
}

class Toggle extends StatelessWidget {
  const Toggle({super.key, required this.label, required this.on, required this.onChanged});

  final String label;
  final bool on;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Tappable(
      onTap: onChanged == null ? null : () => onChanged!(!on),
      toggled: on,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Row(
          children: [
            Expanded(child: Text(label, style: Theme.of(context).textTheme.titleMedium)),
            Container(
              width: 58,
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 3),
              alignment: on ? Alignment.centerRight : Alignment.centerLeft,
              decoration: BoxDecoration(
                color: on ? Palette.teal : p.paper,
                border: Border.all(color: p.ink, width: 2),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  color: p.card,
                  shape: BoxShape.circle,
                  border: Border.all(color: p.ink, width: 2),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class Logo extends StatelessWidget {
  const Logo({super.key, this.size = 48});

  final double size;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final word = size * 0.58;
    return Semantics(
      label: 'Aditok',
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: size,
            height: size,
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              color: Palette.light.cobalt,
              border: Border.all(color: p.ink, width: 2),
              borderRadius: BorderRadius.circular(size * 0.27),
              boxShadow: [BoxShadow(color: p.shadow, offset: const Offset(3, 3))],
            ),
            child: SvgPicture.asset('assets/mark.svg'),
          ),
          SizedBox(width: size * 0.28),
          Text.rich(
            textScaler: TextScaler.noScaling,
            TextSpan(
              style: display(word, color: p.ink),
              children: [
                const TextSpan(text: 'ad'),
                TextSpan(
                  text: 'i',
                  style: display(word, color: p.vermilionText, italic: true),
                ),
                const TextSpan(text: 'tok'),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Loads something, then shows it. On failure it says why and offers another try.
class Loaded<T> extends StatelessWidget {
  const Loaded({super.key, required this.future, required this.retry, required this.builder});

  final Future<T> future;
  final VoidCallback retry;
  final Widget Function(BuildContext, T) builder;

  @override
  Widget build(BuildContext context) => FutureBuilder<T>(
    future: future,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return Problem(message: '${snapshot.error}', retry: retry);
      }
      if (!snapshot.hasData) {
        return Center(child: Text('Loading', style: Theme.of(context).textTheme.bodySmall));
      }
      return builder(context, snapshot.data as T);
    },
  );
}

InputDecoration field(Palette p, String hint) => InputDecoration(
  hintText: hint,
  hintStyle: TextStyle(color: p.muted),
  counterText: '',
  enabledBorder: OutlineInputBorder(
    borderRadius: BorderRadius.circular(16),
    borderSide: BorderSide(color: p.ink, width: 2),
  ),
  focusedBorder: OutlineInputBorder(
    borderRadius: BorderRadius.circular(16),
    borderSide: BorderSide(color: p.cobaltText, width: 3),
  ),
);

class Problem extends StatelessWidget {
  const Problem({super.key, required this.message, required this.retry});

  final String message;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(message, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 14),
              AditokButton('Try again', onPressed: retry),
            ],
          ),
        ),
      ),
    ),
  );
}
