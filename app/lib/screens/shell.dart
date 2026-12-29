import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'home.dart';
import 'learn.dart';
import 'lesson.dart';
import 'library.dart';
import 'nav.dart';
import 'placement.dart';
import 'practice.dart';
import 'profile.dart';
import 'progress.dart';
import 'speak.dart';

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

  @override
  void initState() {
    super.initState();
    if (!widget.session.placeFirst) return;
    widget.session.placeFirst = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_show(PlacementScreen(session: widget.session)));
    });
  }

  void _open(Area area) => setState(() {
    _area = area;
    _visit++;
  });

  Future<void> _show(Widget screen) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        // Screens on top can lead on to others, so they get the same way to move.
        builder: (_) => _nav(wide: false, child: screen),
      ),
    );
    // What was done there changes what the areas say.
    if (mounted) setState(() => _visit++);
  }

  void _startLesson(String id, {String? first}) => _show(
    LessonScreen(
      session: widget.session,
      load: () => widget.session.lesson(id),
      firstExercise: first,
    ),
  );

  Widget _nav({required bool wide, required Widget child}) => Nav(
    wide: wide,
    initial: widget.session.name.characters.firstOrNull?.toUpperCase() ?? '',
    open: _open,
    show: _show,
    startLesson: _startLesson,
    child: child,
  );

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= _wide;
    return _nav(
      wide: wide,
      child: Builder(builder: (context) => _frame(context, wide)),
    );
  }

  Widget _frame(BuildContext context, bool wide) {
    final p = Palette.of(context);
    final key = ValueKey((_area, _visit, widget.session.news)), session = widget.session;
    final page = switch (_area) {
      Area.home => HomeScreen(key: key, session: session),
      Area.learn => LearnScreen(key: key, session: session),
      Area.speak => SpeakScreen(key: key, session: session),
      Area.practice => PracticeScreen(key: key, session: session),
      Area.library => LibraryScreen(key: key, session: session),
      Area.progress => ProgressScreen(key: key, session: session),
      Area.profile => ProfileScreen(key: key, session: session),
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
              child: Row(children: [for (final area in Area.bar) Expanded(child: _tab(area, p))]),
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
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    area.label,
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: on ? FontWeight.w800 : FontWeight.w600,
                      color: color,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
