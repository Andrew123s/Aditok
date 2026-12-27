import 'package:material_ui/material_ui.dart';

import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'home.dart';
import 'learn.dart';
import 'lesson.dart';
import 'profile.dart';

/// Areas appear here once they work. Speak, Practice, Library and Progress are still to come.
enum Area {
  home('Home', Icons.home_outlined),
  learn('Learn', Icons.menu_book_outlined),
  profile('Profile', Icons.person_outline_rounded);

  const Area(this.label, this.icon);

  final String label;
  final IconData icon;
}

/// The bottom bar on phones and the sidebar on wide windows.
class Shell extends StatefulWidget {
  const Shell({super.key, required this.session});

  final Session session;

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  static const _wide = 800.0;

  Area _area = Area.home;
  int _visit = 0;

  void _open(Area area) => setState(() {
    _area = area;
    _visit++;
  });

  Future<void> _startLesson(String id, {String? first}) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => LessonScreen(session: widget.session, lessonId: id, firstExercise: first),
      ),
    );
    // Results change what Home and Learn say.
    if (mounted) setState(() => _visit++);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final wide = MediaQuery.sizeOf(context).width >= _wide;
    final key = ValueKey((_area, _visit));
    final page = switch (_area) {
      Area.home => HomeScreen(
        key: key,
        session: widget.session,
        wide: wide,
        startLesson: _startLesson,
        openLearn: () => _open(Area.learn),
      ),
      Area.learn => LearnScreen(
        key: key,
        session: widget.session,
        wide: wide,
        startLesson: _startLesson,
      ),
      Area.profile => ProfileScreen(key: key, session: widget.session, wide: wide),
    };
    if (!wide) {
      return Scaffold(
        body: SafeArea(child: page),
        bottomNavigationBar: DecoratedBox(
          decoration: BoxDecoration(
            color: p.card,
            border: Border(top: BorderSide(color: p.ink, width: 2)),
          ),
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 10),
              child: Row(
                children: [for (final area in Area.values) Expanded(child: _tab(area, p))],
              ),
            ),
          ),
        ),
      );
    }
    return Scaffold(
      backgroundColor: p.paper,
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            width: 220,
            padding: const EdgeInsets.fromLTRB(18, 28, 18, 18),
            decoration: BoxDecoration(
              color: p.card,
              border: Border(right: BorderSide(color: p.ink, width: 2)),
            ),
            child: ListView(
              children: [
                const Align(alignment: Alignment.centerLeft, child: Logo()),
                const SizedBox(height: 24),
                for (final area in Area.values) _sideLink(area, p),
              ],
            ),
          ),
          Expanded(child: page),
        ],
      ),
    );
  }

  Widget _tab(Area area, Palette p) {
    final on = area == _area;
    return Tappable(
      onTap: () => _open(area),
      button: true,
      selected: on,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 48,
            height: 30,
            decoration: BoxDecoration(
              color: on ? Palette.ochre : null,
              border: Border.all(color: on ? p.ink : p.card, width: 2),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Icon(area.icon, size: 20, color: on ? Palette.onOchre : p.muted),
          ),
          const SizedBox(height: 4),
          Text(
            area.label,
            style: Theme.of(context).textTheme.labelSmall!.copyWith(color: on ? p.ink : p.muted),
          ),
        ],
      ),
    );
  }

  Widget _sideLink(Area area, Palette p) {
    final on = area == _area;
    final color = on ? Palette.onOchre : p.ink;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Tappable(
        onTap: () => _open(area),
        button: true,
        selected: on,
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: on ? Palette.ochre : p.card,
            border: Border.all(color: on ? p.ink : p.card, width: 2),
            borderRadius: BorderRadius.circular(13),
          ),
          child: Row(
            children: [
              Icon(area.icon, size: 22, color: color),
              const SizedBox(width: 12),
              Text(
                area.label,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: on ? FontWeight.w800 : FontWeight.w600,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The scrolling frame shared by the main areas.
class AreaPage extends StatelessWidget {
  const AreaPage({super.key, required this.wide, required this.children});

  final bool wide;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => ListView(
    padding: wide
        ? const EdgeInsets.symmetric(horizontal: 48, vertical: 44)
        : const EdgeInsets.fromLTRB(20, 22, 20, 28),
    children: [
      for (final child in children)
        Align(
          alignment: Alignment.topLeft,
          child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 1000), child: child),
        ),
    ],
  );
}
