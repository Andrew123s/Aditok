import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'exchange.dart';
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

  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    unawaited(_look());
    _timer = Timer.periodic(const Duration(minutes: 1), (_) => _look());
    _followLink();
    if (!widget.session.placeFirst) return;
    widget.session.placeFirst = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_show(PlacementScreen(session: widget.session)));
    });
  }

  @override
  void didUpdateWidget(Shell old) {
    super.didUpdateWidget(old);
    _followLink();
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  /// A friend's link leads to the page that uses its code.
  void _followLink() {
    if (!widget.session.followLink || !widget.session.offersSync) return;
    widget.session.followLink = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Navigator.of(context).popUntil((route) => route.isFirst);
      _open(Area.find);
    });
  }

  Future<void> _look() async {
    final state = WidgetsBinding.instance.lifecycleState;
    if (!widget.session.offersSync) return;
    if (state != null && state != AppLifecycleState.resumed) return;
    try {
      await widget.session.exchange();
    } on ApiException {
      // The next look may work.
    }
  }

  void _open(Area area) => setState(() {
    _area = area;
    _visit++;
  });

  /// Without a meeting place there is nobody to find.
  Iterable<Area> get _areas =>
      Area.values.where((area) => area != Area.find || widget.session.offersSync);

  Future<void> _show(Widget screen) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        // Screens on top can lead on to others, so they get the same way to move.
        builder: (_) => _nav(wide: false, child: screen),
      ),
    );
    // What was done there changes what the areas say.
    if (mounted) setState(() => _visit++);
    await _look();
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
      Area.find => FindScreen(key: key, session: session),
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
              child: Row(
                children: [for (final area in _areas.take(5)) Expanded(child: _tab(area, p))],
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
                for (final area in _areas) _sideLink(area, p),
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
            child: Stack(
              alignment: Alignment.center,
              clipBehavior: Clip.none,
              children: [
                AreaIcon(area, size: 20, color: on ? Palette.onOchre : p.muted),
                if (area == Area.find)
                  Positioned(top: -7, right: 0, child: _Waiting(widget.session.waiting)),
              ],
            ),
          ),
          const SizedBox(height: 4),
          // A long word in large letters gets smaller instead of breaking.
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              area.label,
              style: Theme.of(context).textTheme.labelSmall!.copyWith(color: on ? p.ink : p.muted),
            ),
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
              AreaIcon(area, size: 22, color: color),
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
              if (area == Area.find)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: _Waiting(widget.session.waiting),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// How much is new behind a tab.
/// How much the learner has not seen. Nothing when that is nothing.
class _Waiting extends StatelessWidget {
  const _Waiting(this.waiting);

  final ValueListenable<int> waiting;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: waiting,
    builder: (context, count, _) => count == 0 ? const SizedBox() : _badge(count),
  );

  Widget _badge(int count) => Semantics(
    label: '$count new',
    excludeSemantics: true,
    child: Container(
      constraints: const BoxConstraints(minWidth: 18),
      height: 18,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      alignment: Alignment.center,
      decoration: BoxDecoration(color: Palette.vermilion, borderRadius: BorderRadius.circular(9)),
      child: Text(
        count > 9 ? '9+' : '$count',
        textScaler: TextScaler.noScaling,
        style: const TextStyle(
          color: Palette.cream,
          fontSize: 11,
          height: 1.2,
          fontWeight: FontWeight.w800,
        ),
      ),
    ),
  );
}
