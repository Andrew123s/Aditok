import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'home.dart';
import 'shell.dart';

class LearnScreen extends StatefulWidget {
  const LearnScreen({
    super.key,
    required this.session,
    required this.wide,
    required this.startLesson,
  });

  final Session session;
  final bool wide;
  final StartLesson startLesson;

  @override
  State<LearnScreen> createState() => _LearnScreenState();
}

class _LearnScreenState extends State<LearnScreen> {
  late Future<List<Unit>> _units = widget.session.course();

  @override
  Widget build(BuildContext context) => Loaded(
    future: _units,
    retry: () => setState(() => _units = widget.session.course()),
    builder: (context, units) => AreaPage(
      wide: widget.wide,
      children: [
        Headline('The road to ', 'A1', ', step by step.', size: widget.wide ? 46 : 34),
        const SizedBox(height: 18),
        for (final unit in units)
          Padding(padding: const EdgeInsets.only(bottom: 18), child: _unit(context, unit)),
      ],
    ),
  );

  Widget _unit(BuildContext context, Unit unit) {
    final p = Palette.of(context);
    final (icon, color, note) = switch (unit.state) {
      'done' => (Icons.check_rounded, p.mint, 'Done'),
      'current' => (Icons.menu_book_outlined, Palette.ochre, 'Now'),
      _ => (Icons.menu_book_outlined, p.card, 'Open'),
    };
    final current = unit.state == 'current';
    return Panel(
      color: current ? p.sky : null,
      raised: current,
      child: Column(
        children: [
          IconRow(
            tile: IconTile(icon, color: color),
            title: unit.title,
            detail: unit.example,
            detailLocale: german,
            trailing: Pill(note, color: unit.state == 'done' ? p.mint : null),
          ),
          for (final lesson in unit.lessons) ...[
            const SizedBox(height: 10),
            AditokButton(
              '${lesson.done ? 'Repeat' : 'Start'}: ${lesson.title}, ${lesson.minutes} min',
              look: current && !lesson.done ? ButtonLook.learn : ButtonLook.plain,
              onPressed: () => widget.startLesson(lesson.id),
            ),
          ],
        ],
      ),
    );
  }
}
