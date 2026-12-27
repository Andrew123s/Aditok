import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'nav.dart';

/// Two questions for each unit. The course then starts at the first unit with a miss.
class PlacementScreen extends StatefulWidget {
  const PlacementScreen({super.key, required this.session});

  final Session session;

  @override
  State<PlacementScreen> createState() => _PlacementScreenState();
}

class _PlacementScreenState extends State<PlacementScreen> {
  late Future<List<Exercise>> _questions = widget.session.placement();
  final _answers = <String, String>{};
  int _at = 0;
  String? _start, _problem;
  bool _busy = false;

  Future<void> _send() async {
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      final start = await widget.session.place(_answers);
      if (mounted) setState(() => _start = start);
    } on ApiException catch (error) {
      if (mounted) setState(() => _problem = error.message);
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context), start = _start;
    if (start != null) {
      return TaskPage(
        foot: AditokButton(
          'Done',
          look: ButtonLook.learn,
          onPressed: () => Navigator.of(context).pop(),
        ),
        children: [
          const Headline('Start with ', 'this', ' unit.'),
          const SizedBox(height: 16),
          Panel(
            color: p.mint,
            child: Text(start, style: display(27, color: p.ink)),
          ),
          const SizedBox(height: 14),
          const Text(
            'The units before it are marked as skipped. You can open them at any time. This is a '
            'short check of grammar, so change the starting point if it feels wrong.',
          ),
        ],
      );
    }
    return TaskPage(
      children: [
        const Headline('Which word ', 'fits', '?'),
        const SizedBox(height: 14),
        FutureBuilder(
          future: _questions,
          builder: (context, found) {
            if (found.hasError) {
              return Problem(
                message: '${found.error}',
                retry: () => setState(() => _questions = widget.session.placement()),
              );
            }
            final questions = found.data;
            if (questions == null) return const Text('Loading');
            if (_at >= questions.length) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text('That was the last one.'),
                  const SizedBox(height: 14),
                  AditokButton(
                    'Show my starting point',
                    look: ButtonLook.learn,
                    busy: _busy,
                    onPressed: _send,
                  ),
                  if (_problem != null) Note(_problem!),
                ],
              );
            }
            return _question(p, questions[_at], questions.length);
          },
        ),
      ],
    );
  }

  Widget _question(Palette p, Exercise question, int total) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ProgressLine(done: _at, total: total, label: 'Question ${_at + 1} of $total'),
      const SizedBox(height: 18),
      Text(question.prompt, style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 14),
      GapSentence(before: question.before, after: question.after, size: 34, color: p.ink),
      const SizedBox(height: 26),
      Wrap(
        spacing: 10,
        runSpacing: 10,
        children: [
          for (final word in question.words)
            WordTile(
              word,
              onTap: () => setState(() {
                _answers[question.versionId] = word;
                _at++;
              }),
            ),
        ],
      ),
      const SizedBox(height: 26),
      AditokButton('I do not know', onPressed: () => setState(() => _at++)),
      const SizedBox(height: 10),
      AditokButton('Stop here and show my starting point', busy: _busy, onPressed: _send),
      if (_problem != null) Note(_problem!),
    ],
  );
}
