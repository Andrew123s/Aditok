import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../language.dart';
import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'keys.dart';
import 'nav.dart';
import 'talk.dart';

/// A way through the course for a goal in the learner's own words.
class PathScreen extends StatefulWidget {
  const PathScreen({super.key, required this.session});

  final Session session;

  @override
  State<PathScreen> createState() => _PathScreenState();
}

class _PathScreenState extends State<PathScreen> {
  late Future<GoalPath?> _path = widget.session.path();
  final _wish = TextEditingController();
  bool _busy = false, _again = false;
  String? _problem;

  @override
  void dispose() {
    _wish.dispose();
    super.dispose();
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
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _make() => _try(() async {
    await widget.session.makePath(_wish.text);
    _path = widget.session.path();
    _again = false;
  });

  Future<void> _rehearse(String wish) => _try(() async {
    final nav = Nav.of(context);
    final scene = await widget.session.makeScene(wish);
    if (mounted) await nav.show(TalkScreen(session: widget.session, scene: scene));
  });

  @override
  Widget build(BuildContext context) => TaskPage(
    children: [
      const Headline('The way to ', 'your', ' goal.'),
      const SizedBox(height: 14),
      FutureBuilder(
        future: _path,
        builder: (context, found) {
          if (found.hasError) {
            return Problem(
              message: '${found.error}',
              retry: () => setState(() => _path = widget.session.path()),
            );
          }
          if (found.connectionState != ConnectionState.done) return const Text('Loading');
          final path = found.data;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (path == null || _again) ..._ask(context) else ..._steps(context, path),
              if (_problem != null) Note(_problem!),
            ],
          );
        },
      ),
    ],
  );

  List<Widget> _ask(BuildContext context) => widget.session.can.mara
      ? [
          Text(
            'What do you want to do in ${Speaking.of(context).name}? An AI picks the units that '
            'help and three conversations to rehearse. The rest of the course stays open.',
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _wish,
            minLines: 2,
            maxLines: 5,
            maxLength: 500,
            decoration: field(
              Palette.of(context),
              'For example: I start as a nurse in a hospital in May',
            ),
          ),
          const SizedBox(height: 12),
          AditokButton('Make my path', look: ButtonLook.learn, busy: _busy, onPressed: _make),
        ]
      : [NeedsKey(session: widget.session)];

  List<Widget> _steps(BuildContext context, GoalPath path) {
    final p = Palette.of(context), nav = Nav.of(context);
    final next = path.units.where((u) => !u.done).firstOrNull;
    return [
      Panel(color: p.lilac, child: Text(path.wish)),
      const SubHeading('Units that help'),
      Rows([
        for (final unit in path.units)
          IconRow(
            tile: IconTile(
              unit.done ? Icons.check_rounded : Icons.menu_book_outlined,
              color: unit.done
                  ? p.mint
                  : unit == next
                  ? Palette.ochre
                  : p.sky,
            ),
            title: unit.title,
            detail: unit.why,
            trailing: Pill(unit.level),
            onTap: () {
              Navigator.of(context).pop();
              nav.startLesson(unit.lesson);
            },
          ),
      ]),
      const SubHeading('Rehearse with Mara'),
      Rows([
        for (final talk in path.situations)
          IconRow(
            tile: IconTile(Icons.mic_none_rounded, color: p.rose),
            title: talk.title,
            detail: talk.wish,
            onTap: _busy ? null : () => _rehearse(talk.wish),
          ),
      ]),
      const SizedBox(height: 18),
      Text(
        'An AI chose this path from what you wrote.',
        style: Theme.of(context).textTheme.bodySmall,
      ),
      const SizedBox(height: 14),
      AditokButton(
        'Change the goal',
        busy: _busy,
        onPressed: () => setState(() {
          _wish.text = path.wish;
          _again = true;
        }),
      ),
    ];
  }
}

/// A scene in the learner's own words.
class OwnSceneScreen extends StatefulWidget {
  const OwnSceneScreen({super.key, required this.session});

  final Session session;

  @override
  State<OwnSceneScreen> createState() => _OwnSceneScreenState();
}

class _OwnSceneScreenState extends State<OwnSceneScreen> {
  final _wish = TextEditingController();
  bool _busy = false;
  String? _problem;

  static const _ideas = [
    'A job interview',
    'A debate about a topic in the news',
    'A complaint about a bill',
    'Small talk at a party',
    'A visit to the doctor',
    'A story we invent together',
  ];

  @override
  void dispose() {
    _wish.dispose();
    super.dispose();
  }

  Future<void> _make() async {
    setState(() {
      _busy = true;
      _problem = null;
    });
    final navigator = Navigator.of(context), nav = Nav.of(context);
    try {
      final scene = await widget.session.makeScene(_wish.text);
      if (!mounted) return;
      navigator.pop();
      await nav.show(TalkScreen(session: widget.session, scene: scene));
    } on ApiException catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _problem = error.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => TaskPage(
    children: [
      const Headline('Your ', 'own', ' scene.'),
      const SizedBox(height: 14),
      const Text('Say who Mara should be and what you want from the conversation.'),
      const SizedBox(height: 14),
      TextField(
        controller: _wish,
        minLines: 2,
        maxLines: 5,
        maxLength: 500,
        decoration: field(
          Palette.of(context),
          'For example: I call my landlord because the heating is broken',
        ),
      ),
      const SizedBox(height: 10),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final idea in _ideas)
            Choice(
              idea,
              chosen: _wish.text == idea,
              onTap: () => setState(() => _wish.text = idea),
            ),
        ],
      ),
      const SizedBox(height: 18),
      AditokButton('Make the scene', look: ButtonLook.speak, busy: _busy, onPressed: _make),
      if (_problem != null) Note(_problem!),
    ],
  );
}
