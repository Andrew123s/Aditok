import 'dart:async';

import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../language.dart';
import '../parts.dart';
import '../session.dart';
import '../sound.dart';
import '../theme.dart';
import '../engine/melody.dart';
import 'corrections.dart';
import 'exam.dart';
import 'keys.dart';
import 'lesson.dart';
import 'nav.dart';

class PracticeScreen extends StatefulWidget {
  const PracticeScreen({super.key, required this.session});

  final Session session;

  @override
  State<PracticeScreen> createState() => _PracticeScreenState();
}

class _PracticeScreenState extends State<PracticeScreen> {
  late Future<HomeData> _data = widget.session.home();

  @override
  Widget build(BuildContext context) => Loaded(
    future: _data,
    retry: () => setState(() => _data = widget.session.home()),
    builder: (context, data) {
      final p = Palette.of(context), nav = Nav.of(context), session = widget.session;
      void run(String skill, {bool timed = false}) => nav.show(
        LessonScreen(session: session, load: () => session.practice(skill), timed: timed),
      );
      final weak = data.weak.firstOrNull;
      return AreaPage(
        headline: (size) => weak == null
            ? Headline('Train one ', 'skill', '.', size: size, color: p.tealText)
            : Headline('Train the ', 'weak', ' spot.', size: size, color: p.tealText),
        children: [
          Panel(
            color: Palette.ochre,
            raised: true,
            padding: const EdgeInsets.all(18),
            child: DefaultTextStyle.merge(
              style: const TextStyle(color: Palette.onOchre),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(weak ?? 'A bit of everything', style: display(25, color: Palette.onOchre)),
                  const SizedBox(height: 8),
                  Text(
                    weak == null
                        ? 'Eight exercises from what you have reached so far.'
                        : 'This went wrong lately. Eight exercises, the weakest first.',
                  ),
                  const SizedBox(height: 14),
                  AditokButton(
                    'Start, 5 minutes',
                    look: ButtonLook.learn,
                    onPressed: () => run('mixed'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Rows([
            IconRow(
              tile: IconTile(Area.library.icon!, color: p.mint),
              title: Area.library.label,
              detail: 'Your words, and those to review now',
              onTap: () => nav.open(Area.library),
            ),
            IconRow(
              tile: IconTile(Icons.mic_none_rounded, color: p.rose),
              title: 'Speaking',
              detail: 'Choose a scene with Mara',
              onTap: () => nav.open(Area.speak),
            ),
            if (session.can.speaks) ...[
              IconRow(
                tile: IconTile(Icons.hearing_rounded, color: p.sky),
                title: 'Listening',
                detail: 'Short talks and dictation',
                onTap: () => run('listening'),
              ),
              IconRow(
                tile: IconTile(Icons.graphic_eq_rounded, color: p.rose),
                title: 'Pronunciation',
                detail: 'Say it after Mara and compare the two',
                onTap: () => nav.show(PronunciationScreen(session: session)),
              ),
            ],
            IconRow(
              tile: IconTile(Icons.article_outlined, color: p.mint),
              title: 'Reading',
              detail: 'Short texts with questions',
              onTap: () => run('reading'),
            ),
            IconRow(
              tile: IconTile(Icons.edit_outlined, color: p.lilac),
              title: 'Writing',
              detail: 'Write a few sentences and get feedback',
              onTap: () => nav.show(WritingScreen(session: session)),
            ),
            IconRow(
              tile: IconTile(Icons.extension_outlined, color: p.sky),
              title: 'Grammar',
              detail: 'Endings and word order',
              onTap: () => run('grammar'),
            ),
            IconRow(
              tile: IconTile(Icons.bolt_rounded, color: Palette.ochre),
              title: 'Think in ${Speaking.of(context).name}',
              detail: 'A picture, no translation, against the clock',
              onTap: () => run('pictures', timed: true),
            ),
            IconRow(
              tile: IconTile(Icons.fact_check_outlined, color: p.lilac),
              title: 'Exam practice',
              detail: 'The parts of an exam, with a clock and no hints',
              onTap: () => nav.show(ExamScreen(session: session)),
            ),
            IconRow(
              tile: IconTile(Icons.auto_awesome_outlined, color: p.sky),
              title: 'More exercises',
              detail: 'New ones that an AI makes for you',
              onTap: () => nav.show(ExtraScreen(session: session, weak: data.weak)),
            ),
            IconRow(
              tile: IconTile(Icons.photo_camera_outlined, color: p.mint),
              title: 'Words around you',
              detail: 'Take a photo and learn what is in it',
              onTap: () => nav.show(PhotoScreen(session: session)),
            ),
          ]),
        ],
      );
    },
  );
}

class WritingScreen extends StatefulWidget {
  const WritingScreen({super.key, required this.session, this.task});

  final Session session;

  /// One task to do, such as in an exam. Without it the tasks of the course are offered.
  final String? task;

  @override
  State<WritingScreen> createState() => _WritingScreenState();
}

class _WritingScreenState extends State<WritingScreen> {
  late Future<List<Unit>> _units = widget.session.course();
  final _text = TextEditingController();
  Unit? _unit;
  TextFeedback? _feedback;
  String? _problem;
  bool _busy = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _send(String task) async {
    final text = _text.text.trim();
    if (widget.session.study.joined ? text.length < 4 : text.split(RegExp(r'\s+')).length < 3) {
      setState(() => _problem = 'Write at least one sentence first.');
      return;
    }
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      final feedback = await widget.session.write(task, text);
      if (mounted) setState(() => _feedback = feedback);
    } on ApiException catch (error) {
      if (mounted) setState(() => _problem = error.message);
    }
    if (mounted) setState(() => _busy = false);
  }

  static const _labels = {
    'good': 'What works',
    'structure': 'Structure',
    'vocabulary': 'Words',
    'natural': 'More natural, if you like',
    'tone': 'Tone',
    'next_step': 'Next time',
  };

  @override
  Widget build(BuildContext context) => TaskPage(
    children: [
      Headline('Write in ', Speaking.of(context).name, '.'),
      const SizedBox(height: 14),
      if (!widget.session.can.mara)
        NeedsKey(session: widget.session)
      else
        FutureBuilder(
          future: _units,
          builder: (context, found) {
            if (found.hasError) {
              return Problem(
                message: '${found.error}',
                retry: () => setState(() => _units = widget.session.course()),
              );
            }
            final units = found.data;
            if (units == null) return const Text('Loading');
            final unit =
                _unit ?? units.where((u) => u.state == 'current').firstOrNull ?? units.last;
            return _form(context, units, unit);
          },
        ),
    ],
  );

  Widget _form(BuildContext context, List<Unit> units, Unit unit) {
    final p = Palette.of(context), feedback = _feedback, study = Speaking.of(context);
    final task = widget.task ?? unit.writingTask;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Panel(
          color: p.lilac,
          child: Text(
            task,
            textDirection: directionOf(task),
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _text,
          minLines: 5,
          maxLines: 12,
          maxLength: 2200, // An exam can ask for 250 words.
          textDirection: study.direction,
          decoration: field(p, 'Write here in ${study.name}'),
        ),
        const SizedBox(height: 12),
        AditokButton(
          feedback == null ? 'Get feedback' : 'Check it again',
          look: ButtonLook.learn,
          busy: _busy,
          onPressed: () => _send(task),
        ),
        if (_problem != null) Note(_problem!),
        if (feedback != null) ...[
          const SubHeading('Corrections'),
          if (!feedback.known)
            const Text(
              'Not enough AI models could answer, so this text was not checked for mistakes. Try '
              'again in a few minutes.',
            )
          else if (feedback.corrections.isEmpty)
            const Text('Nothing that two AI models agree on. Mistakes can still be there.')
          else
            for (final correction in feedback.corrections)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Panel(child: CorrectionText(correction, size: 22, verb: 'You wrote')),
              ),
          if (feedback.comments.values.every((c) => c.isEmpty)) ...[
            const SizedBox(height: 14),
            const Text(
              'No other tips this time: no AI model could give any that a second one agreed with.',
            ),
          ],
          for (final MapEntry(key: name, value: label) in _labels.entries)
            if ((feedback.comments[name] ?? '').isNotEmpty) ...[
              const SizedBox(height: 14),
              Text(label, style: Theme.of(context).textTheme.titleMedium),
              Text(feedback.comments[name]!),
            ],
        ],
        if (widget.task == null) const SubHeading('Other tasks'),
        Rows([
          for (final other in units)
            if (widget.task == null && other != unit)
              IconRow(
                tile: IconTile(Icons.edit_outlined, color: p.lilac),
                title: other.title,
                detail: other.writingTask,
                onTap: () => setState(() {
                  _unit = other;
                  _feedback = null;
                  _text.clear();
                }),
              ),
        ]),
      ],
    );
  }
}

/// Mara says a sentence, the learner says it too, and both can be heard after each other.
/// There is no score, because nobody has yet checked one against real listeners.
class PronunciationScreen extends StatefulWidget {
  const PronunciationScreen({super.key, required this.session});

  final Session session;

  @override
  State<PronunciationScreen> createState() => _PronunciationScreenState();
}

class _PronunciationScreenState extends State<PronunciationScreen> {
  late Future<List<Unit>> _units = widget.session.course();
  Recording? _mine;

  /// Both ways of saying the sentence, once they have been compared.
  (Melody, Melody)? _both;
  int _at = 0;
  bool _recording = false;
  String? _note;

  @override
  void dispose() {
    unawaited(widget.session.sounds.stop());
    unawaited(widget.session.sounds.finish());
    super.dispose();
  }

  Future<void> _try(Future<void> Function() work) async {
    try {
      await work();
    } on ApiException catch (error) {
      if (mounted) setState(() => _note = error.message);
    }
  }

  Future<void> _record(String sentence) async {
    final sounds = widget.session.sounds;
    if (!_recording) {
      final started = await sounds.record();
      if (!mounted) return;
      setState(() {
        _recording = started;
        _note = started ? null : 'Allow the microphone in the settings of this device first.';
      });
      return;
    }
    final mine = await sounds.finish();
    if (!mounted) return;
    setState(() {
      _recording = false;
      _mine = mine;
      _both = null;
    });
    if (mine == null) return;
    await _try(() async {
      final both = await widget.session.melodies(sentence, mine);
      if (!mounted) return;
      setState(() {
        _both = both;
        _note = both == null
            ? 'There was too little voice in it to draw. Speak a little louder.'
            : null;
      });
      await widget.session.compared(mine.length);
    });
  }

  Future<void> _compare(String sentence) => _try(() async {
    await widget.session.say(sentence);
    await widget.session.sounds.play([() async => _mine!.wav]);
  });

  @override
  Widget build(BuildContext context) => TaskPage(
    children: [
      const Headline('Say it like ', 'Mara', '.'),
      const SizedBox(height: 10),
      const Text(
        'Listen, record yourself, then hear both. Your recording stays on this device and is gone '
        'when you leave. The lines show how the voices go up and down. They are no score, because '
        'Aditok cannot judge an accent reliably yet.',
      ),
      const SizedBox(height: 16),
      FutureBuilder(
        future: _units,
        builder: (context, found) {
          if (found.hasError) {
            return Problem(
              message: '${found.error}',
              retry: () => setState(() => _units = widget.session.course()),
            );
          }
          if (!found.hasData) return const Text('Loading');
          final sentences = [for (final unit in found.data!) unit.example];
          final sentence = sentences[_at % sentences.length];
          final p = Palette.of(context);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Panel(
                color: p.rose,
                raised: true,
                padding: const EdgeInsets.all(20),
                child: DisplayScale(
                  child: Spoken(sentence, style: display(34, color: p.ink)),
                ),
              ),
              const SizedBox(height: 18),
              AditokButton(
                'Hear Mara',
                onPressed: _recording ? null : () => _try(() => widget.session.say(sentence)),
              ),
              const SizedBox(height: 10),
              AditokButton(
                'Hear Mara slowly',
                onPressed: _recording
                    ? null
                    : () => _try(() => widget.session.say(sentence, slow: true)),
              ),
              const SizedBox(height: 10),
              AditokButton(
                _recording
                    ? 'Stop recording'
                    : _mine == null
                    ? 'Record yourself'
                    : 'Record again',
                look: ButtonLook.speak,
                onPressed: () => _record(sentence),
              ),
              if (_both case final both? when !_recording) ...[
                const SizedBox(height: 18),
                MelodyPanel(mara: both.$1, mine: both.$2),
              ],
              if (_mine != null && !_recording) ...[
                const SizedBox(height: 10),
                AditokButton(
                  'Hear both',
                  look: ButtonLook.learn,
                  onPressed: () => _compare(sentence),
                ),
              ],
              const SizedBox(height: 10),
              AditokButton(
                'Next sentence',
                onPressed: _recording
                    ? null
                    : () => setState(() {
                        _at++;
                        _mine = null;
                        _both = null;
                      }),
              ),
              if (_note != null) Note(_note!),
            ],
          );
        },
      ),
    ],
  );
}

class PhotoScreen extends StatefulWidget {
  const PhotoScreen({super.key, required this.session});

  final Session session;

  @override
  State<PhotoScreen> createState() => _PhotoScreenState();
}

class _PhotoScreenState extends State<PhotoScreen> {
  final _saved = <String>{};
  PhotoWords? _found;
  Image? _picture;
  bool _busy = false;
  String? _note;

  Future<void> _try(Future<void> Function() work) async {
    setState(() => _note = null);
    try {
      await work();
    } on ApiException catch (error) {
      if (mounted) setState(() => _note = error.message);
    } on Exception {
      if (mounted) setState(() => _note = 'The photo could not be opened. Try another one.');
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _take(ImageSource source) => _try(() async {
    final file = await ImagePicker().pickImage(
      source: source,
      maxWidth: 1280,
      maxHeight: 1280,
      imageQuality: 85,
    );
    if (file == null) return;
    final bytes = await file.readAsBytes();
    if (!mounted) return;
    setState(() {
      _busy = true;
      _found = null;
      _picture = Image.memory(bytes, height: 220, fit: BoxFit.contain);
    });
    final found = await widget.session.look(bytes);
    if (mounted) setState(() => _found = found);
  });

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context), found = _found, session = widget.session;
    return TaskPage(
      children: [
        const Headline('Words around ', 'you', '.'),
        const SizedBox(height: 10),
        if (!session.can.sees)
          NeedsKey(session: session)
        else ...[
          const Text(
            'The photo is sent to the AI service once to find words, and Aditok does not keep it. '
            'Leave out people and private papers.',
          ),
          const SizedBox(height: 16),
          if (ImagePicker().supportsImageSource(ImageSource.camera)) ...[
            AditokButton(
              'Take a photo',
              look: ButtonLook.learn,
              busy: _busy,
              onPressed: () => _take(ImageSource.camera),
            ),
            const SizedBox(height: 10),
          ],
          AditokButton('Choose a photo', busy: _busy, onPressed: () => _take(ImageSource.gallery)),
          if (_picture != null) ...[const SizedBox(height: 16), Center(child: _picture)],
          if (found != null) ...[
            const SubHeading('In your photo'),
            Rows([
              for (final word in found.words)
                IconRow(
                  tile: RoundButton(
                    Icons.volume_up_rounded,
                    size: 44,
                    label: 'Hear ${word.target}',
                    onTap: () => _try(() => session.say(word.target)),
                  ),
                  title: word.target,
                  detail: word.meaning,
                  trailing: _saved.contains(word.target)
                      ? Pill('In your Library', color: p.mint)
                      : const Pill('Save'),
                  onTap: _saved.contains(word.target)
                      ? null
                      : () => _try(() async {
                          await session.saveWord(word.target, word.meaning, 'photo');
                          _saved.add(word.target);
                        }),
                ),
            ]),
            const SizedBox(height: 14),
            Panel(
              color: p.mint,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Spoken(found.sentence.target, style: display(24, color: p.ink)),
                  const SizedBox(height: 4),
                  Text(found.sentence.meaning),
                ],
              ),
            ),
            const SizedBox(height: 10),
            Text(
              'An AI chose these words. It can be wrong about what it sees.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ],
        if (_note != null) Note(_note!),
      ],
    );
  }
}

/// Two voices over each other: how high each one goes, and how long it takes.
class MelodyPanel extends StatelessWidget {
  const MelodyPanel({super.key, required this.mara, required this.mine});

  final Melody mara, mine;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    String seconds(Melody m) => '${(m.length.inMilliseconds / 1000).toStringAsFixed(1)} seconds';
    final slower = mine.length.inMilliseconds / mara.length.inMilliseconds;
    final pace = slower > 1.25
        ? 'You took longer than Mara.'
        : slower < 0.8
        ? 'You were quicker than Mara.'
        : 'Your pace is close to hers.';
    Widget name(Color color, String text) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 22, height: 5, color: color),
        const SizedBox(width: 8),
        Text(text, style: const TextStyle(fontWeight: FontWeight.w600)),
      ],
    );
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 18,
            runSpacing: 6,
            children: [
              name(p.cobalt, 'Mara, ${seconds(mara)}'),
              name(Palette.vermilion, 'You, ${seconds(mine)}'),
            ],
          ),
          const SizedBox(height: 12),
          Semantics(
            label: 'Two lines that show how high the voices of Mara and you go. $pace',
            child: SizedBox(
              height: 150,
              child: CustomPaint(
                painter: _Lines([(mara, p.cobalt), (mine, Palette.vermilion)], p.dash),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text('$pace A higher line is a higher voice, a thicker one is louder.'),
        ],
      ),
    );
  }
}

class _Lines extends CustomPainter {
  const _Lines(this.voices, this.middle);

  final List<(Melody, Color)> voices;
  final Color middle;

  @override
  void paint(Canvas canvas, Size size) {
    final centre = size.height / 2;
    canvas.drawLine(
      Offset(0, centre),
      Offset(size.width, centre),
      Paint()
        ..color = middle
        ..strokeWidth = 1,
    );
    for (final (voice, color) in voices) {
      // Both fill the whole width, so that the same word lies in about the same place.
      final wide = size.width / (voice.pitch.length - 1);
      Offset at(int i) => Offset(i * wide, centre - voice.pitch[i]! / 12 * centre);
      for (var i = 1; i < voice.pitch.length; i++) {
        if (voice.pitch[i] == null || voice.pitch[i - 1] == null) continue;
        canvas.drawLine(
          at(i - 1),
          at(i),
          Paint()
            ..color = color
            ..strokeCap = StrokeCap.round
            ..strokeWidth = 2 + 5 * voice.loudness[i],
        );
      }
    }
  }

  @override
  bool shouldRepaint(_Lines old) => old.voices != voices;
}

/// Exercises beyond the course. One AI model writes them and another has to solve them.
class ExtraScreen extends StatefulWidget {
  const ExtraScreen({super.key, required this.session, required this.weak});

  final Session session;
  final List<String> weak;

  @override
  State<ExtraScreen> createState() => _ExtraScreenState();
}

class _ExtraScreenState extends State<ExtraScreen> {
  late Future<List<ExtraLesson>> _made = widget.session.extraLessons();
  bool _busy = false;
  String? _problem;

  Future<void> _open(String id) async {
    await Nav.of(context)
        .show(LessonScreen(session: widget.session, load: () => widget.session.lesson(id)));
  }

  Future<void> _try(Future<void> Function() work) async {
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      await work();
    } on ApiException catch (error) {
      _problem = error.message;
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _made = widget.session.extraLessons();
      });
    }
  }

  Future<void> _make([String? about]) => _try(() async {
    final id = await widget.session.makeLesson(about: about);
    if (mounted) await _open(id);
  });

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context), session = widget.session;
    return TaskPage(
      children: [
        const Headline('More ', 'exercises', '.'),
        const SizedBox(height: 10),
        const Text(
          'An AI writes them for your level. A second one has to solve them, and only those stay '
          'where both agree. No person has read them.',
        ),
        const SizedBox(height: 16),
        if (!session.can.mara)
          NeedsKey(session: session)
        else ...[
          AditokButton(
            widget.weak.isEmpty ? 'Make a lesson' : 'Make one about: ${widget.weak.first}',
            look: ButtonLook.learn,
            busy: _busy,
            onPressed: () => _make(widget.weak.firstOrNull),
          ),
          if (_busy) const Note('This takes up to a minute.'),
        ],
        if (_problem != null) Note(_problem!),
        FutureBuilder(
          future: _made,
          builder: (context, found) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (found.data?.isNotEmpty ?? false) const SubHeading('Made for you'),
              Rows([
                for (final lesson in found.data ?? const <ExtraLesson>[])
                  IconRow(
                    tile: IconTile(Icons.auto_awesome_outlined, color: p.sky),
                    title: lesson.title,
                    trailing: RoundButton(
                      Icons.delete_outline_rounded,
                      size: 44,
                      label: 'Remove ${lesson.title}',
                      onTap: _busy ? null : () => _try(() => session.removeMade(lesson.made)),
                    ),
                    onTap: _busy ? null : () => _open(lesson.id),
                  ),
              ]),
            ],
          ),
        ),
      ],
    );
  }
}
