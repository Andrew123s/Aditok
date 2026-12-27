import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api.dart';
import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'start.dart';

/// The exercises to do now: the missed one first, then those not yet solved.
/// A finished lesson is repeated in full.
List<Exercise> plan(List<Exercise> all, String? first) {
  final open = all.where((e) => !e.done && e.id != first).toList();
  final lead = all.where((e) => e.id == first).toList();
  return lead.isEmpty && open.isEmpty ? all : [...lead, ...open];
}

class LessonScreen extends StatefulWidget {
  const LessonScreen({
    super.key,
    required this.session,
    required this.lessonId,
    this.firstExercise,
  });

  final Session session;
  final String lessonId;
  final String? firstExercise;

  @override
  State<LessonScreen> createState() => _LessonScreenState();
}

class _LessonScreenState extends State<LessonScreen> {
  late Future<Lesson> _lesson = widget.session.lesson(widget.lessonId);

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Loaded(
        future: _lesson,
        retry: () => setState(() => _lesson = widget.session.lesson(widget.lessonId)),
        builder: (context, lesson) => _Run(
          session: widget.session,
          title: lesson.title,
          exercises: plan(lesson.exercises, widget.firstExercise),
        ),
      ),
    ),
  );
}

class _Run extends StatefulWidget {
  const _Run({required this.session, required this.title, required this.exercises});

  final Session session;
  final String title;
  final List<Exercise> exercises;

  @override
  State<_Run> createState() => _RunState();
}

class _RunState extends State<_Run> {
  // Made once so that rebuilding, for example on a theme change, keeps the same plan.
  late final _exercises = widget.exercises;
  int _at = 0, _firstTry = 0;
  bool _finished = false;

  void _solved(bool firstTry) => setState(() {
    if (firstTry) _firstTry++;
    if (_at + 1 < _exercises.length) {
      _at++;
    } else {
      _finished = true;
    }
  });

  @override
  Widget build(BuildContext context) {
    if (_finished) {
      return _Finished(title: widget.title, right: _firstTry, total: _exercises.length);
    }
    final p = Palette.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
              child: Row(
                children: [
                  Tappable(
                    onTap: () => Navigator.of(context).pop(),
                    button: true,
                    label: 'Leave lesson',
                    radius: 13,
                    child: IconTile(Icons.close_rounded, color: p.sky),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: ProgressLine(
                      done: _at,
                      total: _exercises.length,
                      label: 'Exercise ${_at + 1} of ${_exercises.length}',
                    ),
                  ),
                  const SizedBox(width: 14),
                  ExcludeSemantics(
                    child: Text(
                      '${_at + 1} of ${_exercises.length}',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ExerciseView(
                key: ValueKey(_at),
                session: widget.session,
                exercise: _exercises[_at],
                onSolved: _solved,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class ExerciseView extends StatefulWidget {
  const ExerciseView({
    super.key,
    required this.session,
    required this.exercise,
    required this.onSolved,
  });

  final Session session;
  final Exercise exercise;
  final ValueChanged<bool> onSolved;

  @override
  State<ExerciseView> createState() => _ExerciseViewState();
}

class _ExerciseViewState extends State<ExerciseView> {
  final _chosen = <int>[];
  final _clock = Stopwatch()..start();
  Marked? _marked;
  String? _problem;
  bool _busy = false, _hinted = false;

  // Kept until the server has answered, so a repeated send is counted once.
  ({String id, List<String> answer, DateTime at, Duration took})? _unsent;

  Exercise get _exercise => widget.exercise;
  bool get _builds => _exercise.kind == 'build';
  bool get _right => _marked?.correct ?? false;

  void _pick(int index) => setState(() {
    if (_builds) {
      _chosen.contains(index) ? _chosen.remove(index) : _chosen.add(index);
    } else {
      _chosen
        ..clear()
        ..add(index);
    }
    _marked = null;
    _problem = null;
  });

  Future<void> _check() async {
    final answer = [for (final index in _chosen) _exercise.words[index]];
    if (answer.isEmpty) {
      setState(() => _problem = 'Tap a word to begin.');
      return;
    }
    if (_unsent == null || !listEquals(_unsent!.answer, answer)) {
      _unsent = (id: const Uuid().v7(), answer: answer, at: DateTime.now(), took: _clock.elapsed);
    }
    final sending = _unsent!;
    setState(() {
      _busy = true;
      _problem = null;
    });
    Marked? marked;
    String? problem;
    try {
      marked = await widget.session.submit(
        attemptId: sending.id,
        exercise: _exercise,
        answer: sending.answer,
        helped: _hinted,
        took: sending.took,
        at: sending.at,
      );
      _unsent = null;
    } on ApiException catch (error) {
      problem = error.message;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _marked = marked;
      _problem = problem;
      // The reply to a wrong answer is a hint, so later tries count as helped.
      if (marked != null && !marked.correct) _hinted = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final locked = _busy || _right;
    final message =
        _problem ??
        _marked?.message ??
        (_builds
            ? 'Tap words to build the sentence. Tap again to put one back.'
            : 'Tap the word that fits.');
    final color = _problem != null
        ? p.paper
        : switch (_marked?.correct) {
            true => p.mint,
            false => p.rose,
            null => p.paper,
          };
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
            children: [
              Headline(_builds ? 'Build the ' : 'Choose the ', _builds ? 'sentence' : 'word', ''),
              const SizedBox(height: 16),
              Panel(
                color: p.paper,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_exercise.prompt, style: display(23, color: p.ink)),
                    if (_exercise.word != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: '${_exercise.word} ',
                                locale: german,
                                style: const TextStyle(fontWeight: FontWeight.w700),
                              ),
                              if (_exercise.ipa != null)
                                TextSpan(text: '[${_exercise.ipa}]', style: sounds),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              if (_builds) ...[
                DashedFrame(
                  minHeight: 140,
                  child: _chosen.isEmpty
                      ? Text('Your sentence goes here', style: TextStyle(color: p.muted))
                      : Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          children: [
                            for (final index in _chosen)
                              WordTile(
                                _exercise.words[index],
                                placed: true,
                                onTap: locked ? null : () => _pick(index),
                              ),
                          ],
                        ),
                ),
              ] else
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 20),
                  child: GapSentence(
                    before: _exercise.before,
                    after: _exercise.after,
                    filled: _chosen.isEmpty ? null : _exercise.words[_chosen.single],
                    size: 38,
                    color: p.ink,
                  ),
                ),
              const SizedBox(height: 18),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final (index, word) in _exercise.words.indexed)
                    // A used word leaves its space, so the others stay where they are.
                    Visibility.maintain(
                      visible: !_builds || !_chosen.contains(index),
                      child: WordTile(
                        word,
                        placed: _chosen.contains(index),
                        onTap: locked ? null : () => _pick(index),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            children: [
              Semantics(
                liveRegion: true,
                child: Panel(
                  color: color,
                  radius: 16,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  child: Text(message, style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
              ),
              const SizedBox(height: 14),
              _right
                  ? AditokButton(
                      'Next',
                      look: ButtonLook.learn,
                      onPressed: () => widget.onSolved(!_hinted),
                    )
                  : AditokButton(
                      _problem != null && _unsent != null ? 'Send again' : 'Check answer',
                      look: ButtonLook.learn,
                      busy: _busy,
                      onPressed: _check,
                    ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Finished extends StatelessWidget {
  const _Finished({required this.title, required this.right, required this.total});

  final String title;
  final int right, total;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return NarrowPage(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Headline('Lesson ', 'finished', '.', size: 46, color: p.tealText),
          const SizedBox(height: 18),
          Panel(
            color: p.mint,
            child: Text(
              right == total
                  ? 'All $total right on the first try.'
                  : '$right of $total right on the first try. '
                        'The others come back on Home until they work without a hint.',
            ),
          ),
          const SizedBox(height: 14),
          Text(title, style: Theme.of(context).textTheme.bodySmall),
          const Spacer(),
          const SizedBox(height: 28),
          AditokButton(
            'Done',
            look: ButtonLook.learn,
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }
}
