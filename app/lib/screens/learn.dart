import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'nav.dart';
import 'placement.dart';

class LearnScreen extends StatefulWidget {
  const LearnScreen({super.key, required this.session});

  final Session session;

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
      headline: (size) => Headline('The road to ', 'A1', ', step by step.', size: size),
      children: [
        IconRow(
          tile: IconTile(Icons.signpost_outlined, color: Palette.of(context).mint),
          title: 'Find my starting point',
          detail: '24 questions. Every unit stays open.',
          onTap: () => Nav.of(context).show(PlacementScreen(session: widget.session)),
        ),
        const SizedBox(height: 12),
        for (final unit in units)
          Padding(padding: const EdgeInsets.only(bottom: 18), child: _unit(context, unit)),
      ],
    ),
  );

  Widget _unit(BuildContext context, Unit unit) {
    final p = Palette.of(context);
    final (icon, color, note) = switch (unit.state) {
      'done' => (Icons.check_rounded, p.mint, 'Done'),
      'skipped' => (Icons.redo_rounded, p.sky, 'Skipped'),
      'current' => (Icons.menu_book_outlined, Palette.ochre, 'Now'),
      _ => (Icons.menu_book_outlined, p.card, 'Open'),
    };
    final current = unit.state == 'current';
    final next = current ? unit.lessons.where((l) => !l.done).firstOrNull : null;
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
              look: lesson == next ? ButtonLook.learn : ButtonLook.plain,
              onPressed: () => Nav.of(context).startLesson(lesson.id),
            ),
          ],
        ],
      ),
    );
  }
}
