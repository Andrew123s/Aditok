import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api.dart';
import '../language.dart';
import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'library.dart';
import 'nav.dart';
import 'start.dart';
import 'words.dart';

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
    required this.load,
    this.firstExercise,
    this.timed = false,
  });

  final Session session;

  /// Gets a lesson of the course or a set of practice exercises.
  final Future<Lesson> Function() load;
  final String? firstExercise;

  /// Shows how long each answer took, to practise without translating first.
  final bool timed;

  @override
  State<LessonScreen> createState() => _LessonScreenState();
}

class _LessonScreenState extends State<LessonScreen> {
  late Future<Lesson> _lesson = widget.load();

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Loaded(
        future: _lesson,
        retry: () => setState(() => _lesson = widget.load()),
        builder: (context, lesson) => _Run(
          session: widget.session,
          lesson: lesson,
          exercises: plan(lesson.exercises, widget.firstExercise),
          // Someone who comes for one missed sentence has seen the start already.
          introduce: widget.firstExercise == null,
          timed: widget.timed,
        ),
      ),
    ),
  );
}

class _Run extends StatefulWidget {
  const _Run({
    required this.session,
    required this.lesson,
    required this.exercises,
    required this.introduce,
    required this.timed,
  });

  final Session session;
  final Lesson lesson;
  final List<Exercise> exercises;
  final bool introduce, timed;

  @override
  State<_Run> createState() => _RunState();
}

class _RunState extends State<_Run> {
  // Made once so that rebuilding, for example on a theme change, keeps the same plan.
  late final _exercises = widget.exercises;
  late bool _introducing =
      widget.introduce &&
      (widget.lesson.newWords.isNotEmpty ||
          widget.lesson.note.isNotEmpty ||
          widget.lesson.signs.isNotEmpty);
  int _at = 0, _firstTry = 0;
  late bool _finished = _exercises.isEmpty;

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
      return _Finished(title: widget.lesson.title, right: _firstTry, total: _exercises.length);
    }
    if (_introducing) {
      return _Intro(
        session: widget.session,
        lesson: widget.lesson,
        start: () => setState(() => _introducing = false),
      );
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
                timed: widget.timed,
                onDone: _solved,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// What a lesson teaches, before the first exercise.
class _Intro extends StatelessWidget {
  const _Intro({required this.session, required this.lesson, required this.start});

  final Session session;
  final Lesson lesson;
  final VoidCallback start;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return TaskPage(
      leave: 'Leave lesson',
      foot: AditokButton('Start the exercises', look: ButtonLook.learn, onPressed: start),
      children: [
        Text(lesson.unitTitle, style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 4),
        Headline('', lesson.title, ''),
        const SizedBox(height: 16),
        if (lesson.note.isNotEmpty) Panel(color: p.sky, child: Text(lesson.note)),
        if (lesson.signs.isNotEmpty) ...[
          const SizedBox(height: 14),
          if (session.can.speaks) const Text('Tap a sign to hear it.'),
          const SizedBox(height: 10),
          Directionality(
            textDirection: Speaking.of(context).direction,
            child: Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final (:sign, :sound) in lesson.signs)
                  _SignTile(sign, sound, onTap: session.can.speaks ? () => _say(sign) : null),
              ],
            ),
          ),
        ],
        if (lesson.newWords.isNotEmpty) ...[
          if (session.can.speaks) const Text('Tap a word to hear it.'),
          const SizedBox(height: 6),
          Rows([
            for (final word in lesson.newWords)
              IconRow(
                tile: PictureTile(
                  word.picture,
                  without: session.can.speaks ? Icons.volume_up_outlined : Icons.notes_rounded,
                ),
                title: word.target,
                detail: [
                  if (!session.preferences.immersion || word.picture.isEmpty) word.meaning,
                  if (word.plural.isNotEmpty) 'plural ${word.plural}',
                  if (word.sound.isNotEmpty) '[${word.sound}]',
                ].join(', '),
                onTap: session.can.speaks ? () => _say(word.target) : null,
              ),
          ]),
        ],
      ],
    );
  }

  Future<void> _say(String word) async {
    try {
      await session.say(word);
    } on ApiException {
      // Not hearing a word here changes nothing. The exercises say what is wrong.
    }
  }
}

/// One sign of a script with its sound.
class _SignTile extends StatelessWidget {
  const _SignTile(this.sign, this.sound, {required this.onTap});

  final String sign, sound;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Tappable(
      onTap: onTap,
      button: true,
      child: Container(
        constraints: const BoxConstraints(minWidth: 74),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: p.sky,
          border: Border.all(color: p.ink, width: 2),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          children: [
            Spoken(sign, style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w700)),
            Text(sound, style: sounds),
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
    required this.onDone,
    this.timed = false,
    this.onAnswer,
    this.plays = true,
  });

  final Session session;
  final Exercise exercise;
  final bool timed;

  /// Whether the recording starts by itself.
  final bool plays;

  /// In an exam the answer goes here and nothing is said about it. It can be empty.
  final void Function(List<String> answer, Duration took)? onAnswer;

  /// Tells whether the first try without help was right.
  final ValueChanged<bool> onDone;

  @override
  State<ExerciseView> createState() => _ExerciseViewState();
}

class _ExerciseViewState extends State<ExerciseView> {
  final _chosen = <int>[];
  final _typed = TextEditingController();
  final _clock = Stopwatch()..start();
  Marked? _marked;
  String? _problem;
  bool _busy = false, _hinted = false, _reporting = false, _reported = false;

  // Kept until the server has answered, so a repeated send is counted once.
  ({String id, List<String> answer, DateTime at, Duration took})? _unsent;

  Exercise get _exercise => widget.exercise;
  bool get _right => _marked?.correct ?? false;

  @override
  void initState() {
    super.initState();
    if (_exercise.sound && widget.plays) unawaited(_play());
  }

  @override
  void dispose() {
    // An exam goes on playing, because several questions can belong to one recording.
    if (_exercise.sound && widget.onAnswer == null) unawaited(widget.session.sounds.stop());
    _typed.dispose();
    super.dispose();
  }

  Future<void> _play({bool slow = false}) async {
    try {
      await widget.session.sayExercise(_exercise, slow: slow);
    } on ApiException catch (error) {
      if (mounted) setState(() => _problem = error.message);
    }
  }

  void _pick(int index) => setState(() {
    if (_exercise.builds) {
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
    final typed = _typed.text.trim();
    final answer = _exercise.typed
        ? [if (typed.isNotEmpty) typed]
        : [for (final index in _chosen) _exercise.words[index]];
    if (widget.onAnswer case final hand?) return hand(answer, _clock.elapsed);
    if (answer.isEmpty) {
      setState(
        () => _problem = _exercise.typed ? 'Write your answer first.' : 'Tap a word to begin.',
      );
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
      if (marked?.correct ?? false) _clock.stop();
      // The reply to a wrong answer is a hint, so later tries count as helped.
      if (marked != null && !marked.correct) _hinted = true;
    });
  }

  Future<void> _report(String reason) async {
    setState(() => _reporting = false);
    try {
      await widget.session.reportProblem('exercise:${_exercise.versionId}', reason);
      if (mounted) setState(() => _reported = true);
    } on ApiException catch (error) {
      if (mounted) setState(() => _problem = error.message);
    }
  }

  (String, String) get _headline => switch (_exercise.kind) {
    'build' => ('Build the ', 'sentence'),
    'choose' => ('Choose the ', 'word'),
    'picture' => ('Find the ', 'word'),
    'hear' => ('Listen for the ', 'meaning'),
    'listen' => ('Listen and ', 'answer'),
    'dictate' => ('Write what you ', 'hear'),
    'read' => ('Read and ', 'answer'),
    'sign' => ('Find the ', 'sign'),
    _ => ('Write it in ', Speaking.of(context).name),
  };

  String get _help => switch (_exercise.kind) {
    'build' => 'Tap words to build the sentence. Tap again to put one back.',
    'dictate' => 'Listen as often as you like. Capitals and full stops do not matter.',
    'type' => switch (Speaking.of(context).code) {
      'de' => 'You can write ae, oe, ue and ss if your keyboard has no umlauts.',
      'ja' => 'You can also write it in hiragana or in Latin letters.',
      'zh' || 'ko' || 'ru' || 'hi' => 'You can also write it in Latin letters.',
      'en' || 'sw' || 'nl' => 'Capitals and full stops do not matter.',
      _ => 'Missing accents are fine. The right spelling is shown afterwards.',
    },
    'choose' || 'picture' => 'Tap the word that fits.',
    'sign' => 'Tap the sign that makes this sound.',
    _ => 'Tap the right answer.',
  };

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final (before, accent) = _headline;
    final color = _problem != null
        ? p.paper
        : switch (_marked?.correct) {
            true => p.mint,
            false => p.rose,
            null => p.paper,
          };
    final solution = _marked?.solution;
    final seconds = (_clock.elapsedMilliseconds / 1000).toStringAsFixed(1);
    final message = [
      _problem ?? _marked?.message ?? _help,
      if (_problem == null && solution != null) 'It is: $solution',
      if (_problem == null && widget.timed && _right) 'You needed $seconds seconds.',
    ].join(' ');
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
            children: [
              Headline(before, accent, ''),
              const SizedBox(height: 16),
              ..._question(p),
              const SizedBox(height: 18),
              _answer(p),
              if (_long) ...[const SizedBox(height: 18), ..._text],
              if (_right && _exercise.meaning.isNotEmpty) ...[
                const SizedBox(height: 18),
                Panel(color: p.mint, child: Text(_exercise.meaning)),
              ],
              const SizedBox(height: 22),
              if (widget.onAnswer != null)
                const SizedBox()
              else if (_reported)
                const Text('Thank you. The problem is noted.')
              else if (_reporting)
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final reason in [
                      'The ${Speaking.of(context).name} is wrong',
                      'My answer should be right',
                      'The sound is wrong',
                      'Something else',
                    ])
                      Choice(reason, chosen: false, onTap: () => _report(reason)),
                  ],
                )
              else
                Align(
                  alignment: Alignment.centerLeft,
                  child: Tappable(
                    onTap: () => setState(() => _reporting = true),
                    button: true,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text(
                        'Something wrong here?',
                        style: TextStyle(
                          color: p.muted,
                          fontWeight: FontWeight.w600,
                          decoration: TextDecoration.underline,
                        ),
                      ),
                    ),
                  ),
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
              if (_right)
                AditokButton(
                  'Next',
                  look: ButtonLook.learn,
                  onPressed: () => widget.onDone(!_hinted),
                )
              else ...[
                AditokButton(
                  widget.onAnswer != null
                      ? (_chosen.isEmpty && _typed.text.trim().isEmpty ? 'Skip' : 'Next question')
                      : _problem != null && _unsent != null
                      ? 'Send again'
                      : 'Check answer',
                  look: ButtonLook.learn,
                  busy: _busy,
                  onPressed: _check,
                ),
                if (solution != null) ...[
                  const SizedBox(height: 10),
                  AditokButton('Leave it for later', onPressed: () => widget.onDone(false)),
                ],
              ],
            ],
          ),
        ),
      ],
    );
  }

  /// Under a long text nobody would find the question, so there the text comes last.
  bool get _long => _exercise.text.length > 600;

  List<Widget> get _text {
    final e = _exercise;
    return [
      if (e.text.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Panel(
            child: widget.onAnswer != null
                ? Spoken(e.text, style: const TextStyle(fontSize: 18, height: 1.55))
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Readable(
                        e.text,
                        session: widget.session,
                        style: const TextStyle(fontSize: 18, height: 1.55),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Tap a word to see what it means.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
          ),
        ),
    ];
  }

  List<Widget> _question(Palette p) {
    final e = _exercise;
    // The picture replaces the meaning, or there would be nothing to think about.
    final prompt = widget.timed && e.picture.isNotEmpty
        ? 'What is this in ${Speaking.of(context).name}?'
        : e.prompt;
    return [
      if (e.title.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Text(
            e.title,
            textDirection: directionOf(e.title),
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
      if (e.task.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Text(e.task, textDirection: directionOf(e.task)),
        ),
      if (!_long) ..._text,
      if (e.sound)
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Row(
            children: [
              RoundButton(Icons.volume_up_rounded, label: 'Listen', size: 64, onTap: _play),
              const SizedBox(width: 14),
              RoundButton(
                Icons.slow_motion_video_rounded,
                label: 'Listen slowly',
                size: 52,
                onTap: () => _play(slow: true),
              ),
              if (widget.onAnswer == null) ...[
                const SizedBox(width: 14),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Choice(
                      'Street noise',
                      chosen: widget.session.street,
                      onTap: () async {
                        await widget.session.setStreet(!widget.session.street);
                        if (mounted) setState(() {});
                        await _play();
                      },
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      if (e.picture.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Center(child: PictureTile(e.picture, size: 128)),
        ),
      Panel(
        color: p.paper,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              prompt,
              textDirection: directionOf(prompt),
              style: display(23, color: p.ink),
            ),
            if (e.word != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: '${e.word} ',
                        locale: Speaking.of(context).locale,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      if (e.ipa != null) TextSpan(text: '[${e.ipa}]', style: sounds),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    ];
  }

  Widget _answer(Palette p) {
    final e = _exercise, locked = _busy || _right;
    if (e.typed) {
      return TextField(
        controller: _typed,
        enabled: !locked,
        minLines: 1,
        maxLines: 3,
        maxLength: 300,
        autocorrect: false,
        enableSuggestions: false,
        textDirection: Speaking.of(context).direction,
        textInputAction: TextInputAction.done,
        style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
        decoration: field(p, 'Your answer'),
        onChanged: (_) => setState(() => _marked = _problem = null),
        onSubmitted: (_) => _check(),
      );
    }
    final gap = e.before.isNotEmpty || e.after.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (e.builds)
          Padding(
            padding: const EdgeInsets.only(bottom: 18),
            child: DashedFrame(
              minHeight: 140,
              child: _chosen.isEmpty
                  ? Text('Your sentence goes here', style: TextStyle(color: p.muted))
                  : Wrap(
                      textDirection: Speaking.of(context).direction,
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        for (final index in _chosen)
                          WordTile(
                            e.words[index],
                            placed: true,
                            onTap: locked ? null : () => _pick(index),
                          ),
                      ],
                    ),
            ),
          )
        else if (gap)
          Padding(
            padding: const EdgeInsets.only(top: 20, bottom: 38),
            child: GapSentence(
              before: e.before,
              after: e.after,
              filled: _chosen.isEmpty ? null : e.words[_chosen.single],
              size: 38,
              color: p.ink,
            ),
          ),
        Wrap(
          textDirection: e.foreignOptions ? Speaking.of(context).direction : null,
          spacing: 10,
          runSpacing: 10,
          children: [
            for (final (index, word) in e.words.indexed)
              // A used word leaves its space, so the others stay where they are.
              Visibility.maintain(
                visible: !e.builds || !_chosen.contains(index),
                child: WordTile(
                  word,
                  foreign: e.foreignOptions,
                  placed: _chosen.contains(index),
                  onTap: locked ? null : () => _pick(index),
                ),
              ),
          ],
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
              total == 0
                  ? 'Nothing to practise here yet. Finish a lesson first.'
                  : right == total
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
