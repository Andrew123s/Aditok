import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../language.dart';
import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'keys.dart';
import 'lesson.dart';
import 'nav.dart';
import 'practice.dart';
import 'talk.dart';

/// Practice in the shape of the exam that fits the language and the level.
class ExamScreen extends StatefulWidget {
  const ExamScreen({super.key, required this.session});

  final Session session;

  @override
  State<ExamScreen> createState() => _ExamScreenState();
}

class _ExamScreenState extends State<ExamScreen> {
  late Future<ExamInfo> _info = widget.session.exam();
  bool _busy = false;
  String? _problem;

  Future<void> _go(Future<Widget> Function() make) async {
    final nav = Nav.of(context);
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      final screen = await make();
      if (!mounted) return;
      await nav.show(screen);
      _info = widget.session.exam();
    } on ApiException catch (error) {
      _problem = error.message;
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<Widget> _test([MockExam? mock]) async {
    final parts = await widget.session.startExam(mock);
    return _TestScreen(
      session: widget.session,
      parts: [
        for (final x in parts)
          if (x.key != 'listening' || widget.session.can.speaks) x,
      ],
    );
  }

  /// A whole exam: its questions in one go, and each task to write or to say by itself.
  List<Widget> _whole(MockExam mock) {
    final p = Palette.of(context), session = widget.session;
    final parts = mock.parts.where((x) => x.key != 'listening' || session.can.speaks);
    final titles = [for (final (n, x) in parts.indexed) n == 0 ? x.title : x.title.toLowerCase()];
    return [
      const SubHeading('A whole practice exam'),
      Rows([
        IconRow(
          tile: IconTile(Icons.timer_outlined, color: p.sky),
          title: titles.join(', '),
          detail:
              '${parts.map((x) => '${x.title}: ${count(x.questions, 'question')} in ${x.minutes} minutes').join('. ')}. '
              '${mock.note.isEmpty ? 'As long and in the same parts as the real one.' : mock.note}',
          onTap: _busy ? null : () => _go(() => _test(mock)),
        ),
        if (session.can.mara)
          for (final task in mock.tasks)
            IconRow(
              tile: task.writes
                  ? IconTile(Icons.edit_outlined, color: p.lilac)
                  : IconTile(Icons.record_voice_over_outlined, color: p.rose),
              title: task.title,
              detail: task.writes
                  ? 'Writing, about ${task.amount} ${const {'zh', 'ja', 'ko'}.contains(session.study.code) ? 'characters' : 'words'}'
                  : 'Speaking, about ${count(task.amount, 'minute')}, with Mara',
              onTap: _busy
                  ? null
                  : () => _go(
                      () async => task.writes
                          ? WritingScreen(session: session, task: task.text)
                          : TalkScreen(session: session, scene: await session.examScene(task.text)),
                    ),
            ),
      ]),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context), session = widget.session;
    final small = Theme.of(context).textTheme.bodySmall;
    return TaskPage(
      children: [
        const Headline('Exam ', 'practice', '.'),
        const SizedBox(height: 14),
        FutureBuilder(
          future: _info,
          builder: (context, found) {
            if (found.hasError) {
              return Problem(
                message: '${found.error}',
                retry: () => setState(() => _info = session.exam()),
              );
            }
            final info = found.data;
            if (info == null) return const Text('Loading');
            // What cannot be heard here is left out and not counted as wrong.
            final parts = info.parts.where((x) => x.key != 'listening' || session.can.speaks);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Panel(
                  color: p.cobalt,
                  raised: true,
                  child: DefaultTextStyle.merge(
                    style: const TextStyle(color: Palette.cream),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text('In the style of', style: small!.copyWith(color: Palette.cream)),
                        Text(info.name, style: display(27, color: Palette.cream)),
                        const SizedBox(height: 8),
                        Text(
                          '${parts.map((x) => '${x.title}: ${count(x.questions, 'question')}').join('. ')}. '
                          'No hints, and the result comes at the end.',
                        ),
                        if (info.note.isNotEmpty) ...[const SizedBox(height: 8), Text(info.note)],
                        const SizedBox(height: 14),
                        AditokButton(
                          'Start the test',
                          look: ButtonLook.onCobalt,
                          busy: _busy,
                          onPressed: () => _go(_test),
                        ),
                      ],
                    ),
                  ),
                ),
                for (final mock in info.mocks) ..._whole(mock),
                if (info.writes || info.speaks) const SubHeading('Writing and speaking'),
                if ((info.writes || info.speaks) && !session.can.mara)
                  NeedsKey(session: session)
                else
                  Rows([
                    if (info.writes)
                      IconRow(
                        tile: IconTile(Icons.edit_outlined, color: p.lilac),
                        title: 'Writing task',
                        detail: 'A new task each time, with corrections and comments',
                        onTap: _busy
                            ? null
                            : () => _go(() async {
                                final task = await session.examTask();
                                return WritingScreen(session: session, task: task);
                              }),
                      ),
                    if (info.speaks)
                      IconRow(
                        tile: IconTile(Icons.record_voice_over_outlined, color: p.rose),
                        title: 'Speaking task',
                        detail: 'Mara is the examiner. The report comes at the end.',
                        onTap: _busy
                            ? null
                            : () => _go(() async {
                                final scene = await session.examScene();
                                return TalkScreen(session: session, scene: scene);
                              }),
                      ),
                  ]),
                if (_problem != null) Note(_problem!),
                if (info.results.isNotEmpty) ...[
                  const SubHeading('Your results'),
                  Rows([
                    for (final r in info.results)
                      IconRow(
                        tile: IconTile(Icons.fact_check_outlined, color: p.mint),
                        title: '${r.name}, ${longDate(r.takenAt!)}',
                        detail: r.parts.map((x) => '${x.title} ${x.right} of ${x.of}').join(', '),
                      ),
                  ]),
                ],
                const SizedBox(height: 18),
                Text(
                  'These are Aditok\'s own questions at level ${info.level}. They are not from the '
                  'exam, the exam\'s makers have nothing to do with them, and a result here is no '
                  'certificate and no promise that you pass.',
                  style: small,
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

/// One part after another, each with its own time.
class _TestScreen extends StatefulWidget {
  const _TestScreen({required this.session, required this.parts});

  final Session session;
  final List<ExamPart> parts;

  @override
  State<_TestScreen> createState() => _TestScreenState();
}

class _TestScreenState extends State<_TestScreen> {
  final _answers = <ExamAnswer>[];
  Timer? _clock;
  int _part = 0, _at = 0;
  late Duration _left = widget.parts[_part].time;
  ExamResult? _result;
  String? _problem;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  @override
  void dispose() {
    _clock?.cancel();
    unawaited(widget.session.sounds.stop());
    super.dispose();
  }

  void _tick() {
    setState(() => _left -= const Duration(seconds: 1));
    if (_left <= Duration.zero) {
      // What is left of this part counts as not answered.
      final open = widget.parts[_part].questions.skip(_at);
      _answers.addAll([for (final q in open) ExamAnswer(q, const [], Duration.zero)]);
      _nextPart();
    }
  }

  void _answered(List<String> answer, Duration took) {
    final questions = widget.parts[_part].questions;
    _answers.add(ExamAnswer(questions[_at], answer, took));
    if (_at + 1 < questions.length) {
      setState(() => _at++);
    } else {
      _nextPart();
    }
  }

  void _nextPart() {
    unawaited(widget.session.sounds.stop());
    if (_part + 1 < widget.parts.length) {
      setState(() {
        _part++;
        _at = 0;
        _left = widget.parts[_part].time;
      });
    } else {
      _clock?.cancel();
      _finish();
    }
  }

  Future<void> _finish() async {
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      final result = await widget.session.finishExam(_answers);
      if (mounted) setState(() => _result = result);
    } on ApiException catch (error) {
      if (mounted) setState(() => _problem = error.message);
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context), result = _result;
    if (result != null) return _ResultPage(result: result);
    if (_busy || _problem != null) {
      return Scaffold(
        body: _problem == null
            ? const Center(child: Text('Marking your answers'))
            : Problem(message: _problem!, retry: _finish),
      );
    }
    final part = widget.parts[_part];
    final time = '${_left.inMinutes}:${(_left.inSeconds % 60).toString().padLeft(2, '0')}';
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
                  child: Row(
                    children: [
                      const LeaveButton(label: 'Leave the test'),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(part.title, style: Theme.of(context).textTheme.titleMedium),
                            const SizedBox(height: 4),
                            ProgressLine(
                              done: _at,
                              total: part.questions.length,
                              label: 'Question ${_at + 1} of ${part.questions.length}',
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 14),
                      Pill(time, color: _left.inSeconds < 60 ? p.rose : null),
                    ],
                  ),
                ),
                Expanded(
                  child: ExerciseView(
                    key: ValueKey((_part, _at)),
                    session: widget.session,
                    exercise: part.questions[_at],
                    onDone: (_) {},
                    onAnswer: _answered,
                    // Questions about one recording come while it goes on.
                    plays: _at == 0 || part.questions[_at].title != part.questions[_at - 1].title,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ResultPage extends StatelessWidget {
  const _ResultPage({required this.result});

  final ExamResult result;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return TaskPage(
      foot: AditokButton(
        'Done',
        look: ButtonLook.learn,
        onPressed: () => Navigator.of(context).pop(),
      ),
      children: [
        const Headline('Your ', 'result', '.'),
        const SizedBox(height: 16),
        for (final part in result.parts)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Panel(
              color: part.right * 10 >= part.of * 8 ? p.mint : p.sky,
              child: Row(
                children: [
                  Expanded(child: Text(part.title, style: Theme.of(context).textTheme.titleMedium)),
                  Text('${part.right} of ${part.of}', style: display(24, color: p.ink)),
                ],
              ),
            ),
          ),
        const Text('Aditok does not turn this into a pass or a fail.'),
        if (result.mistakes.isNotEmpty) ...[
          const SubHeading('What went wrong'),
          for (final m in result.mistakes)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Panel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(m.prompt, textDirection: directionOf(m.prompt)),
                    if (m.sentence.isNotEmpty) Spoken(m.sentence),
                    const SizedBox(height: 6),
                    Text('Right: ${m.right}', style: const TextStyle(fontWeight: FontWeight.w700)),
                    Text(m.yours.isEmpty ? 'You gave no answer.' : 'Yours: ${m.yours}'),
                    if (m.why.isNotEmpty) Text(m.why),
                  ],
                ),
              ),
            ),
        ],
      ],
    );
  }
}
