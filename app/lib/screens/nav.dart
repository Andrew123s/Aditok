import 'package:material_ui/material_ui.dart';

import '../parts.dart';
import '../theme.dart';

/// Every main area. The bottom bar has room for the first five; Practice leads to the library, and
/// the initial in the corner to the others. The sidebar shows all.
enum Area {
  home('Home', Icons.home_outlined),
  learn('Learn', Icons.menu_book_outlined),
  speak('Speak', Icons.mic_none_rounded),
  find('Find', null),
  practice('Practice', Icons.adjust_rounded),
  library('Library', Icons.layers_outlined),
  progress('Progress', Icons.bar_chart_rounded),
  profile('Profile', Icons.person_outline_rounded);

  const Area(this.label, this.icon);

  final String label;

  /// Null for the goggles, which are drawn.
  final IconData? icon;
}

class AreaIcon extends StatelessWidget {
  const AreaIcon(this.area, {super.key, required this.size, required this.color});

  final Area area;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => area.icon == null
      ? CustomPaint(size: Size.square(size), painter: _Goggles(color))
      : Icon(area.icon, size: size, color: color);
}

/// Goggles with a strap, in the style of the other icons.
class _Goggles extends CustomPainter {
  const _Goggles(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24);
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final glass = Path()
      ..moveTo(7, 6)
      ..lineTo(17, 6)
      ..quadraticBezierTo(20.5, 6, 20.5, 9.5)
      ..lineTo(20.5, 13)
      ..quadraticBezierTo(20.5, 18, 16.5, 18)
      ..quadraticBezierTo(14.5, 18, 13.7, 16)
      ..quadraticBezierTo(12, 13, 10.3, 16)
      ..quadraticBezierTo(9.5, 18, 7.5, 18)
      ..quadraticBezierTo(3.5, 18, 3.5, 13)
      ..lineTo(3.5, 9.5)
      ..quadraticBezierTo(3.5, 6, 7, 6)
      ..close();
    canvas
      ..drawPath(glass, line)
      ..drawLine(const Offset(1, 9.5), const Offset(1, 13.5), line)
      ..drawLine(const Offset(23, 9.5), const Offset(23, 13.5), line)
      ..drawLine(const Offset(7.5, 11), const Offset(9.5, 9), line);
  }

  @override
  bool shouldRepaint(_Goggles old) => color != old.color;
}

/// Moves between the main areas from anywhere inside them.
class Nav extends InheritedWidget {
  const Nav({
    super.key,
    required this.wide,
    required this.initial,
    required this.open,
    required this.show,
    required this.startLesson,
    required super.child,
  });

  final bool wide;
  final String initial;
  final void Function(Area) open;

  /// Opens a full screen. The area behind it is loaded again afterwards.
  final Future<void> Function(Widget screen) show;
  final void Function(String id, {String? first}) startLesson;

  static Nav of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<Nav>()!;

  @override
  bool updateShouldNotify(Nav old) => wide != old.wide || initial != old.initial;
}

/// The scrolling frame and headline shared by the main areas.
class AreaPage extends StatelessWidget {
  const AreaPage({super.key, required this.headline, this.corner, required this.children});

  final Widget Function(double size) headline;

  /// Where the initial leads on a phone.
  final Area? corner;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final nav = Nav.of(context), p = Palette.of(context);
    final corner = this.corner ?? Area.progress;
    return ListView(
      padding: nav.wide
          ? const EdgeInsets.symmetric(horizontal: 48, vertical: 44)
          : const EdgeInsets.fromLTRB(20, 22, 20, 28),
      children: [
        for (final child in [
          nav.wide
              ? headline(46)
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: headline(33)),
                    const SizedBox(width: 12),
                    Tappable(
                      onTap: () => nav.open(corner),
                      button: true,
                      label: corner.label,
                      radius: 24,
                      child: Container(
                        width: 48,
                        height: 48,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: Palette.ochre,
                          shape: BoxShape.circle,
                          border: Border.all(color: p.ink, width: 2),
                        ),
                        child: corner == Area.progress
                            ? Text(
                                nav.initial,
                                textScaler: TextScaler.noScaling,
                                style: display(20, color: Palette.onOchre),
                              )
                            : Icon(corner.icon, color: Palette.onOchre),
                      ),
                    ),
                  ],
                ),
          SizedBox(height: nav.wide ? 28 : 18),
          ...children,
        ])
          Align(
            alignment: Alignment.topLeft,
            child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 1000), child: child),
          ),
      ],
    );
  }
}

/// A full screen with a way back, for one task.
class TaskPage extends StatelessWidget {
  const TaskPage({super.key, required this.children, this.foot, this.leave = 'Back'});

  final List<Widget> children;
  final Widget? foot;
  final String leave;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Column(
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: LeaveButton(label: leave),
                    ),
                    const SizedBox(height: 16),
                    ...children,
                  ],
                ),
              ),
              if (foot != null)
                Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 20), child: foot),
            ],
          ),
        ),
      ),
    ),
  );
}

class LeaveButton extends StatelessWidget {
  const LeaveButton({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => Tappable(
    onTap: () => Navigator.of(context).pop(),
    button: true,
    label: label,
    radius: 13,
    child: IconTile(Icons.close_rounded, color: Palette.of(context).sky),
  );
}

/// A heading inside a page.
class SubHeading extends StatelessWidget {
  const SubHeading(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 28, bottom: 8),
    child: Semantics(
      header: true,
      child: Text(text, style: display(22, color: Palette.of(context).ink)),
    ),
  );
}

/// Rows with dashed lines between them.
class Rows extends StatelessWidget {
  const Rows(this.children, {super.key});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final (n, child) in children.indexed) ...[if (n > 0) const DashedLine(), child],
    ],
  );
}

/// What just happened, in one short box that a screen reader reads out.
class Note extends StatelessWidget {
  const Note(this.text, {super.key, this.color});

  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 14),
    child: Semantics(
      liveRegion: true,
      child: Panel(
        color: color ?? Palette.of(context).paper,
        radius: 16,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Text(text, style: const TextStyle(fontWeight: FontWeight.w600)),
      ),
    ),
  );
}

/// A round button with an icon, such as to hear something.
class RoundButton extends StatelessWidget {
  const RoundButton(
    this.icon, {
    super.key,
    required this.label,
    required this.onTap,
    this.size = 48,
    this.color = Palette.ochre,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Tappable(
      onTap: onTap,
      button: true,
      label: label,
      radius: size / 2,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(color: p.ink, width: 2),
        ),
        child: Icon(
          icon,
          size: size * .5,
          color: color == Palette.ochre ? Palette.onOchre : Palette.cream,
        ),
      ),
    );
  }
}

const monthNames = [
  'January', 'February', 'March', 'April', 'May', 'June', 'July', //
  'August', 'September', 'October', 'November', 'December',
];

String longDate(DateTime day) => '${day.day} ${monthNames[day.month - 1]} ${day.year}';

String count(int n, String one, [String? many]) => n == 1 ? '1 $one' : '$n ${many ?? '${one}s'}';

String length(int seconds) =>
    seconds < 90 ? '$seconds seconds' : '${(seconds / 60).round()} minutes';
