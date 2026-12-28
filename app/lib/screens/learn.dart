import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../language.dart';
import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'languages.dart' show levels;
import 'nav.dart';
import 'path.dart';
import 'placement.dart';

class LearnScreen extends StatefulWidget {
  const LearnScreen({super.key, required this.session});

  final Session session;

  @override
  State<LearnScreen> createState() => _LearnScreenState();
}

class _LearnScreenState extends State<LearnScreen> {
  late Future<List<Unit>> _units = widget.session.course();

  /// The level that is shown. Null shows the one the learner is at.
  String? _shown;

  /// Units the learner opened or closed by hand. Without that, one unit per level is open, because a
  /// level has up to 186 lessons.
  final _opened = <String, bool>{};

  Future<void> _startAt(Unit unit) async {
    try {
      await widget.session.choose(widget.session.study, unit: unit.id);
      if (!mounted) return;
      setState(() {
        _shown = null;
        _units = widget.session.course();
      });
    } on ApiException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message)));
      }
    }
  }

  @override
  Widget build(BuildContext context) => Loaded(
    future: _units,
    retry: () => setState(() => _units = widget.session.course()),
    builder: (context, units) {
      final now = (units.where((u) => u.state == 'current').firstOrNull ?? units.last).cefr;
      final shown = _shown ?? now;
      final here = units.where((u) => u.cefr == shown).toList();
      final first = here.where((u) => u.state == 'current').firstOrNull ?? here.first;
      final all = {for (final u in units) u.cefr};
      return AreaPage(
        headline: (size) =>
            Headline('${Speaking.of(context).name} ', shown, ', step by step.', size: size),
        children: [
          if (all.length > 1) ...[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final level in all)
                  Choice(
                    level,
                    chosen: level == shown,
                    onTap: () => setState(() => _shown = level),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            Text(levels[shown]?.$2 ?? ''),
            const SizedBox(height: 14),
          ],
          IconRow(
            tile: IconTile(Icons.signpost_outlined, color: Palette.of(context).mint),
            title: 'Find my starting point',
            detail: 'About twelve questions. Every unit stays open.',
            onTap: () => Nav.of(context).show(PlacementScreen(session: widget.session)),
          ),
          IconRow(
            tile: IconTile(Icons.route_outlined, color: Palette.of(context).lilac),
            title: 'A path to your goal',
            detail: 'Say what you need the language for',
            onTap: () => Nav.of(context).show(PathScreen(session: widget.session)),
          ),
          const SizedBox(height: 12),
          if (shown != now) ...[
            AditokButton(
              'Make $shown my level',
              look: ButtonLook.learn,
              onPressed: () => _startAt(here.first),
            ),
            const SizedBox(height: 18),
          ],
          for (final unit in here)
            Padding(
              padding: const EdgeInsets.only(bottom: 18),
              child: _unit(context, unit, _opened[unit.id] ?? unit == first),
            ),
        ],
      );
    },
  );

  Widget _unit(BuildContext context, Unit unit, bool open) {
    final p = Palette.of(context);
    final (icon, color, note) = switch (unit.state) {
      'done' => (Icons.check_rounded, p.mint, 'Done'),
      'skipped' => (Icons.redo_rounded, p.sky, 'Skipped'),
      'current' => (Icons.menu_book_outlined, Palette.ochre, 'Now'),
      _ => (
        Icons.menu_book_outlined,
        p.card,
        '${unit.lessons.where((l) => l.done).length} of ${unit.lessons.length}',
      ),
    };
    final current = unit.state == 'current';
    final next = current ? unit.lessons.where((l) => !l.done).firstOrNull : null;
    return Panel(
      color: current ? p.sky : null,
      raised: current,
      child: Column(
        children: [
          Semantics(
            expanded: open,
            child: IconRow(
              tile: IconTile(icon, color: color),
              title: unit.title,
              detail: unit.example,
              detailLocale: Speaking.of(context).locale,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Pill(note, color: unit.state == 'done' ? p.mint : null),
                  Icon(open ? Icons.expand_less_rounded : Icons.expand_more_rounded),
                ],
              ),
              onTap: () => setState(() => _opened[unit.id] = !open),
            ),
          ),
          if (open && unit.culture.isNotEmpty) ...[
            const SizedBox(height: 6),
            Panel(color: p.lilac, child: Text(unit.culture)),
          ],
          if (open)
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
