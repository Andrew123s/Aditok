import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../language.dart';
import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'nav.dart';

/// How long until a word returns, in as few letters as fit on a button.
String wait(int minutes) => switch (minutes) {
  < 60 => '$minutes min',
  < 24 * 60 => '${(minutes / 60).round()} h',
  < 60 * 24 * 60 => count((minutes / 60 / 24).round(), 'day'),
  _ => count((minutes / 60 / 24 / 30).round(), 'month'),
};

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key, required this.session});

  final Session session;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  late Future<(List<Word>, List<Word>)> _data = _load();

  Future<(List<Word>, List<Word>)> _load() async =>
      (await widget.session.wordsDue(), await widget.session.words());

  @override
  Widget build(BuildContext context) => Loaded(
    future: _data,
    retry: () => setState(() => _data = _load()),
    builder: (context, data) => _Library(
      key: ObjectKey(data),
      session: widget.session,
      due: data.$1,
      all: data.$2,
      reload: () => setState(() => _data = _load()),
    ),
  );
}

class _Library extends StatefulWidget {
  const _Library({
    super.key,
    required this.session,
    required this.due,
    required this.all,
    required this.reload,
  });

  final Session session;
  final List<Word> due, all;
  final VoidCallback reload;

  @override
  State<_Library> createState() => _LibraryState();
}

class _LibraryState extends State<_Library> {
  late final _left = [...widget.due];
  final _target = TextEditingController(), _meaning = TextEditingController();
  String? _article;
  bool _shown = false, _busy = false;
  String? _note;

  @override
  void dispose() {
    _target.dispose();
    _meaning.dispose();
    super.dispose();
  }

  Future<void> _try(Future<void> Function() work) async {
    setState(() {
      _busy = true;
      _note = null;
    });
    try {
      await work();
    } on ApiException catch (error) {
      _note = error.message;
    }
    if (mounted) setState(() => _busy = false);
  }

  void _show([String? article]) {
    setState(() {
      _article = article;
      _shown = true;
    });
    unawaited(_try(() => widget.session.say(_left.first.target)));
  }

  Future<void> _grade(String answer) => _try(() async {
    await widget.session.review(_left.first.id, answer);
    if (!mounted) return;
    setState(() {
      _left.removeAt(0);
      _shown = false;
      _article = null;
    });
    if (_left.isEmpty) widget.reload();
  });

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final small = Theme.of(context).textTheme.bodySmall;
    return AreaPage(
      headline: (size) => _left.isEmpty
          ? Headline('No words ', 'due', ' now.', size: size)
          : Headline('${count(_left.length, 'word')} ', 'due', ' now.', size: size),
      children: [
        if (_left.isNotEmpty)
          _card(_left.first)
        else
          Text(
            widget.all.isEmpty
                ? 'Finish a lesson with new words and they appear here. You can also save words '
                      'from Mara and from photos.'
                : 'Each word comes back shortly before you would forget it.',
          ),
        if (_note != null) Note(_note!),
        const SubHeading('Add a word'),
        TextField(
          controller: _target,
          maxLength: 200,
          decoration: field(p, 'The word in ${Speaking.of(context).name}'),
        ),
        const SizedBox(height: 10),
        TextField(controller: _meaning, maxLength: 300, decoration: field(p, 'What it means')),
        const SizedBox(height: 10),
        AditokButton(
          'Save word',
          onPressed: _busy
              ? null
              : () => _try(() async {
                  final word = _target.text.trim(), meaning = _meaning.text.trim();
                  if (word.isEmpty || meaning.isEmpty) {
                    setState(() => _note = 'Fill in both fields.');
                    return;
                  }
                  await widget.session.saveWord(word, meaning, 'own');
                  widget.reload();
                }),
        ),
        if (widget.all.isNotEmpty) ...[
          SubHeading('Your ${count(widget.all.length, 'word')}'),
          Rows([
            for (final word in widget.all)
              IconRow(
                tile: word.picture.isEmpty
                    ? IconTile(Icons.layers_outlined, color: p.sky)
                    : PictureTile(word.picture),
                title: word.target,
                detail: [
                  word.meaning,
                  if (word.plural.isNotEmpty) 'plural ${word.plural}',
                ].join(', '),
                trailing: Pill(
                  switch (word.status) {
                    'new' => 'New',
                    'slipping' => 'Slipping',
                    'strong' => 'Strong',
                    _ => 'Learning',
                  },
                  color: switch (word.status) {
                    'strong' => p.mint,
                    'slipping' => p.rose,
                    _ => null,
                  },
                ),
                onTap: () => _open(word),
              ),
          ]),
          const SizedBox(height: 8),
          Text('Strong words should stay for three weeks or more.', style: small),
        ],
      ],
    );
  }

  void _open(Word word) => Nav.of(context).show(_WordScreen(session: widget.session, word: word));

  Widget _card(Word word) {
    final p = Palette.of(context);
    final articles = Speaking.of(context).articles;
    final article = word.article(articles), noun = article != null;
    final base = noun ? word.target.split(' ').last : word.target;
    final shown = _shown;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Panel(
          color: p.cobalt,
          raised: true,
          padding: const EdgeInsets.all(22),
          child: DefaultTextStyle.merge(
            style: const TextStyle(color: Palette.cream, fontSize: 17),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 170),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (noun)
                    GapSentence(
                      before: '',
                      after: ' $base',
                      filled: shown ? article : null,
                      size: 36,
                      color: Palette.cream,
                    )
                  else
                    DisplayScale(
                      child: Spoken(base, style: display(36, color: Palette.cream)),
                    ),
                  const SizedBox(height: 14),
                  if (!shown)
                    Text(noun ? 'Which article, and what does it mean?' : 'What does it mean?')
                  else ...[
                    Text(
                      '${word.picture} ${word.meaning}'.trim(),
                      style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w700),
                    ),
                    if (word.sound.isNotEmpty) Text('[${word.sound}]', style: sounds),
                    if (word.plural.isNotEmpty) Text('Plural: ${word.plural}'),
                    if (_article != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        _article == article
                            ? 'The article is right.'
                            : 'It is $article, not $_article.',
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 16),
        if (!shown && noun)
          Row(
            children: [
              for (final (n, article) in articles.indexed) ...[
                if (n > 0) const SizedBox(width: 10),
                Expanded(child: AditokButton(article, onPressed: () => _show(article))),
              ],
            ],
          )
        else if (!shown)
          AditokButton('Show the meaning', look: ButtonLook.learn, onPressed: _show)
        else
          LayoutBuilder(
            builder: (context, box) => Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (answer, label, color) in [
                  ('again', 'Again', p.rose),
                  ('hard', 'Hard', p.card),
                  ('good', 'Good', p.mint),
                  ('easy', 'Easy', p.sky),
                ])
                  SizedBox(
                    // Four in a row, or two with large text.
                    width: MediaQuery.textScalerOf(context).scale(16) > 22
                        ? (box.maxWidth - 8) / 2
                        : (box.maxWidth - 24) / 4,
                    child: Tappable(
                      onTap: _busy ? null : () => _grade(answer),
                      button: true,
                      radius: 16,
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 62),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: color,
                          border: Border.all(color: p.ink, width: 2),
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(label, style: const TextStyle(fontWeight: FontWeight.w800)),
                            Text(
                              wait(word.returns[answer] ?? 1),
                              style: const TextStyle(fontSize: 14),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// A word's picture, from the emoji of the device.
class PictureTile extends StatelessWidget {
  const PictureTile(this.picture, {super.key, this.size = 44, this.without = Icons.notes_rounded});

  final String picture;
  final double size;

  /// Stands there when a word has no picture.
  final IconData without;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: p.paper,
          border: Border.all(color: p.ink, width: 2),
          borderRadius: BorderRadius.circular(size * .3),
        ),
        child: picture.isEmpty
            ? Icon(without, size: size * .5)
            : Text(
                picture,
                textScaler: TextScaler.noScaling,
                style: TextStyle(fontSize: size * .5, height: 1.15),
              ),
      ),
    );
  }
}

class _WordScreen extends StatefulWidget {
  const _WordScreen({required this.session, required this.word});

  final Session session;
  final Word word;

  @override
  State<_WordScreen> createState() => _WordScreenState();
}

class _WordScreenState extends State<_WordScreen> {
  String? _problem;

  Future<void> _try(Future<void> Function() work) async {
    try {
      await work();
    } on ApiException catch (error) {
      if (mounted) setState(() => _problem = error.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final word = widget.word, p = Palette.of(context);
    return TaskPage(
      children: [
        if (word.picture.isNotEmpty)
          Align(alignment: Alignment.centerLeft, child: PictureTile(word.picture, size: 88)),
        const SizedBox(height: 16),
        DisplayScale(
          child: Spoken(word.target, style: display(40, color: p.ink)),
        ),
        const SizedBox(height: 6),
        Text(word.meaning, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
        if (word.sound.isNotEmpty) Text('[${word.sound}]', style: sounds),
        if (word.plural.isNotEmpty) Text('Plural: ${word.plural}'),
        const SizedBox(height: 6),
        Text(
          'From ${switch (word.source) {
            'lesson' => 'a lesson',
            'mara' => 'a conversation with Mara',
            'photo' => 'one of your photos',
            'reading' => 'a text',
            _ => 'you',
          }}',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 20),
        AditokButton(
          'Hear it',
          look: ButtonLook.learn,
          onPressed: () => _try(() => widget.session.say(word.target)),
        ),
        const SizedBox(height: 10),
        AditokButton(
          'Remove from the Library',
          onPressed: () => _try(() async {
            await widget.session.removeWord(word.id);
            if (context.mounted) Navigator.of(context).pop();
          }),
        ),
        if (_problem != null) Note(_problem!),
      ],
    );
  }
}
