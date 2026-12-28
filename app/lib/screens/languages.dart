import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../language.dart';
import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'nav.dart';

/// The levels, what they are for, and roughly which test fits. Only the European letters are used
/// in the courses. The other tests have levels of their own, so these pairs are not official.
const levels = {
  'Pre-A1': ('First words', 'Sounds, greetings and the first ten words'),
  'A1': ('Beginner', 'Simple sentences about you and your day'),
  'A2': ('Elementary', 'Shopping, plans and what happened yesterday'),
  'B1': ('Intermediate', 'Travel, stories and your opinion'),
  'B2': ('Upper intermediate', 'Arguments, work and the news'),
  'C1': ('Advanced', 'Precise and formal language, for university and exams'),
  'C2': ('Mastery', 'Nuance, style and difficult texts'),
};
const _tests = {
  'ja': {'A1': 'JLPT N5', 'A2': 'JLPT N4', 'B1': 'JLPT N3', 'B2': 'JLPT N2', 'C1': 'JLPT N1'},
  'ko': {
    'A1': 'TOPIK 1',
    'A2': 'TOPIK 2',
    'B1': 'TOPIK 3',
    'B2': 'TOPIK 4',
    'C1': 'TOPIK 5',
    'C2': 'TOPIK 6',
  },
  'zh': {
    'A1': 'HSK 1 and 2',
    'A2': 'HSK 3',
    'B1': 'HSK 4',
    'B2': 'HSK 5 and 6',
    'C1': 'HSK 7',
    'C2': 'HSK 8 and 9',
  },
  'ru': {
    'A1': 'TORFL Elementary',
    'A2': 'TORFL Basic',
    'B1': 'TORFL 1',
    'B2': 'TORFL 2',
    'C1': 'TORFL 3',
    'C2': 'TORFL 4',
  },
  'en': {
    'A2': 'Cambridge Key',
    'B1': 'Cambridge Preliminary',
    'B2': 'Cambridge First',
    'C1': 'Cambridge Advanced',
    'C2': 'Cambridge Proficiency',
  },
};

/// What was chosen. Without a level the placement test finds it.
typedef Start = ({Study study, String? level});

/// Asks for a language, then for the language to learn it from where there are several, then for
/// a level. Hands the choice to [then], which decides what comes next.
class LanguageScreen extends StatefulWidget {
  const LanguageScreen({super.key, required this.session, required this.then});

  final Session session;
  final Future<void> Function(BuildContext context, Start start) then;

  @override
  State<LanguageScreen> createState() => _LanguageScreenState();
}

class _LanguageScreenState extends State<LanguageScreen> {
  late Future<List<Study>> _studies = widget.session.studies();

  void _open(Widget screen) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));

  void _pick(List<Study> all, Study study) {
    final same = all.where((s) => s.code == study.code).toList();
    same.length > 1 ? _open(_BaseScreen(studies: same, then: _level)) : _level(study);
  }

  void _level(Study study) => study.levels.length > 1
      ? _open(LevelScreen(study: study, then: widget.then))
      : widget.then(context, (study: study, level: null));

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return TaskPage(
      children: [
        const Headline('Which ', 'language', '?'),
        const SizedBox(height: 10),
        const Text('Each one has its own lessons, words and progress. You can learn several.'),
        const SizedBox(height: 16),
        FutureBuilder(
          future: _studies,
          builder: (context, found) {
            if (found.hasError) {
              return Problem(
                message: '${found.error}',
                retry: () => setState(() => _studies = widget.session.studies()),
              );
            }
            final all = found.data;
            if (all == null) return const Text('Loading');
            final once = {for (final s in all.reversed) s.code: s}.values.toList()
              ..sort((a, b) => a.name.compareTo(b.name));
            return Rows([
              for (final study in once)
                IconRow(
                  tile: CodeTile(study, color: p.sky),
                  title: study.name,
                  detail: study.ownName,
                  detailLocale: study.locale,
                  trailing: all.any((s) => s.code == study.code && s.begun)
                      ? Pill('Started', color: p.mint)
                      : null,
                  onTap: () => _pick(all, study),
                ),
            ]);
          },
        ),
      ],
    );
  }
}

/// A language as its two letters. Flags stand for countries, and most of these are spoken in many.
class CodeTile extends StatelessWidget {
  const CodeTile(this.study, {super.key, required this.color});

  final Study study;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return ExcludeSemantics(
      child: Container(
        width: 44,
        height: 44,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: color,
          border: Border.all(color: p.ink, width: 2),
          borderRadius: BorderRadius.circular(13),
        ),
        child: Text(
          study.code.toUpperCase(),
          textScaler: TextScaler.noScaling,
          style: display(17, color: p.ink),
        ),
      ),
    );
  }
}

class _BaseScreen extends StatelessWidget {
  const _BaseScreen({required this.studies, required this.then});

  final List<Study> studies;
  final ValueChanged<Study> then;

  @override
  Widget build(BuildContext context) => TaskPage(
    children: [
      const Headline('Which one do you ', 'know', '?'),
      const SizedBox(height: 10),
      const Text(
        'New English words and sentences are translated into this language. The buttons and the '
        'grammar notes stay in simple English.',
      ),
      const SizedBox(height: 16),
      Rows([
        for (final study in studies)
          IconRow(
            tile: const IconTile(Icons.translate_rounded, color: Palette.ochre),
            title: study.taughtInOwn,
            detail: study.taughtInName,
            onTap: () => then(study),
          ),
      ]),
    ],
  );
}

class LevelScreen extends StatefulWidget {
  const LevelScreen({super.key, required this.study, required this.then});

  final Study study;
  final Future<void> Function(BuildContext context, Start start) then;

  @override
  State<LevelScreen> createState() => _LevelScreenState();
}

class _LevelScreenState extends State<LevelScreen> {
  bool _busy = false;
  String? _problem;

  Future<void> _choose(String? level) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      await widget.then(context, (study: widget.study, level: level));
    } on ApiException catch (error) {
      _problem = error.message;
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context), study = widget.study;
    final tests = _tests[study.code] ?? const {};
    return TaskPage(
      children: [
        Headline('How much ', study.name, ' do you know?'),
        const SizedBox(height: 16),
        Panel(
          color: p.mint,
          raised: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Not sure? About twelve questions find the unit to start with.'),
              const SizedBox(height: 12),
              AditokButton(
                'Take the placement test',
                look: ButtonLook.learn,
                busy: _busy,
                onPressed: () => _choose(null),
              ),
            ],
          ),
        ),
        const SubHeading('Or start at a level'),
        Rows([
          for (final level in study.levels)
            IconRow(
              tile: LevelTile(level, color: level == study.level ? Palette.ochre : p.sky),
              title: levels[level]?.$1 ?? level,
              detail: [
                levels[level]?.$2 ?? '',
                if (tests[level] != null) 'near ${tests[level]}',
              ].join(', '),
              trailing: level == study.level ? const Pill('Now') : null,
              onTap: () => _choose(level),
            ),
        ]),
        if (_problem != null) Note(_problem!),
        const SizedBox(height: 14),
        Text(
          'The letters are the European levels (CEFR). '
          '${tests.isEmpty ? '' : 'The names of other tests are a rough comparison. '}'
          'Nothing is locked: you can open every level at any time and change it in Profile.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}

class LevelTile extends StatelessWidget {
  const LevelTile(this.level, {super.key, required this.color});

  final String level;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Semantics(
      label: level,
      excludeSemantics: true,
      child: Container(
        width: 58,
        height: 44,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: color,
          border: Border.all(color: p.ink, width: 2),
          borderRadius: BorderRadius.circular(13),
        ),
        child: Text(
          level,
          textScaler: TextScaler.noScaling,
          style: display(
            level.length > 2 ? 14 : 18,
            color: color == Palette.ochre ? Palette.onOchre : p.ink,
          ),
        ),
      ),
    );
  }
}

/// The languages already begun, each with its own level, and the way to a new one.
class MyLanguages extends StatefulWidget {
  const MyLanguages({super.key, required this.session});

  final Session session;

  @override
  State<MyLanguages> createState() => _MyLanguagesState();
}

class _MyLanguagesState extends State<MyLanguages> {
  late Future<List<Study>> _studies = widget.session.studies();

  Future<void> _change(BuildContext context, Start start) async {
    final navigator = Navigator.of(context);
    await widget.session.choose(start.study, level: start.level, test: start.level == null);
    navigator.popUntil((route) => route.isFirst);
  }

  void _show(Widget screen) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return TaskPage(
      children: [
        const Headline('Your ', 'languages', '.'),
        const SizedBox(height: 16),
        FutureBuilder(
          future: _studies,
          builder: (context, found) {
            if (found.hasError) {
              return Problem(
                message: '${found.error}',
                retry: () => setState(() => _studies = widget.session.studies()),
              );
            }
            final all = found.data;
            if (all == null) return const Text('Loading');
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final study in all.where((s) => s.begun))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: Panel(
                      color: study.current ? p.sky : null,
                      raised: study.current,
                      child: Column(
                        children: [
                          IconRow(
                            tile: CodeTile(study, color: study.current ? Palette.ochre : p.sky),
                            title: study.title,
                            detail:
                                '${study.level}: ${study.lessonsDone} of ${study.lessonsTotal} '
                                'lessons finished',
                            trailing: study.current ? const Pill('Now') : null,
                          ),
                          const SizedBox(height: 10),
                          if (!study.current) ...[
                            AditokButton(
                              'Continue ${study.name}',
                              look: ButtonLook.learn,
                              onPressed: () async {
                                final navigator = Navigator.of(context);
                                await widget.session.choose(study);
                                navigator.popUntil((route) => route.isFirst);
                              },
                            ),
                            const SizedBox(height: 10),
                          ],
                          AditokButton(
                            'Change the level',
                            onPressed: () => _show(LevelScreen(study: study, then: _change)),
                          ),
                        ],
                      ),
                    ),
                  ),
                const SizedBox(height: 6),
                AditokButton(
                  'Learn another language',
                  look: ButtonLook.speak,
                  onPressed: () => _show(LanguageScreen(session: widget.session, then: _change)),
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}
