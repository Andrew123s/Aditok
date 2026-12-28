import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../language.dart';
import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'nav.dart';

/// Finds the unit to start with. Each unit has two questions. A unit with both right leads to a
/// harder one and a miss to an easier one, so a few of them are enough for the whole course.
class PlacementScreen extends StatefulWidget {
  const PlacementScreen({super.key, required this.session});

  final Session session;

  @override
  State<PlacementScreen> createState() => _PlacementScreenState();
}

/// The search through the units: everything below [low] is known, and from [high] on it is not.
class Search {
  Search(this.units, int from) : _next = _nearest(units, from);

  /// The units with questions, from easy to hard.
  final List<int> units;
  int low = 0;
  late int high = units.length;
  int _next;

  static int _nearest(List<int> units, int from) {
    // A beginner is not sent to the first unit, or the search would only creep upwards.
    if (from == 0) return units.length ~/ 3;
    final at = units.indexWhere((u) => u >= from);
    return at < 0 ? units.length - 1 : at;
  }

  bool get over => low >= high;
  int get unit => units[_next];

  void note({required bool known}) {
    known ? low = _next + 1 : high = _next;
    _next = (low + high) ~/ 2;
  }

  /// How many units are left to ask about at most.
  int get left => (high - low).bitLength;
}

class _PlacementScreenState extends State<PlacementScreen> {
  late Future<void> _loading = _load();
  late Map<int, List<Exercise>> _questions;
  late Search _search;
  final _answers = <String, String>{};
  int _asked = 0, _at = 0;
  ({String title, String level})? _start;
  String? _problem;
  bool _busy = false;

  Future<void> _load() async {
    final (:questions, :from) = await widget.session.placement();
    _questions = {};
    for (final q in questions) {
      (_questions[q.unit] ??= []).add(q);
    }
    _search = Search(_questions.keys.toList()..sort(), from);
  }

  /// An empty answer means that the learner does not know.
  Future<void> _answer(Exercise question, String word) async {
    if (_busy) return;
    _answers[question.versionId] = word;
    final asked = _questions[_search.unit]!;
    setState(() {
      _asked++;
      _at++;
      _problem = null;
    });
    if (word.isNotEmpty && _at < asked.length) return;
    setState(() => _busy = true);
    try {
      final known =
          word.isNotEmpty &&
          await widget.session.allRight({
            for (final q in asked) q.versionId: _answers[q.versionId]!,
          });
      if (!mounted) return;
      _search.note(known: known);
      _at = 0;
      if (_search.over) return await _finish();
    } on ApiException catch (error) {
      _problem = error.message;
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _finish() async {
    setState(() => _busy = true);
    try {
      _start = await widget.session.place(_answers);
    } on ApiException catch (error) {
      _problem = error.message;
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
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (start.level.isNotEmpty) Pill('Level ${start.level}'),
                const SizedBox(height: 8),
                Text(start.title, style: display(27, color: p.ink)),
              ],
            ),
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
          future: _loading,
          builder: (context, found) {
            if (found.hasError) {
              return Problem(
                message: '${found.error}',
                retry: () => setState(() => _loading = _load()),
              );
            }
            if (found.connectionState != ConnectionState.done) return const Text('Loading');
            if (_search.over) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text('That was the last one.'),
                  const SizedBox(height: 14),
                  AditokButton(
                    'Show my starting point',
                    look: ButtonLook.learn,
                    busy: _busy,
                    onPressed: _finish,
                  ),
                  if (_problem != null) Note(_problem!),
                ],
              );
            }
            final asked = _questions[_search.unit]!;
            return _question(p, asked[_at.clamp(0, asked.length - 1)]);
          },
        ),
      ],
    );
  }

  Widget _question(Palette p, Exercise question) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ProgressLine(
        done: _asked,
        total: _asked + 2 * _search.left - _at,
        label: 'Question ${_asked + 1}',
      ),
      const SizedBox(height: 18),
      Text(question.prompt, style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 14),
      GapSentence(before: question.before, after: question.after, size: 34, color: p.ink),
      const SizedBox(height: 26),
      Directionality(
        textDirection: Speaking.of(context).direction,
        child: Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            for (final word in question.words)
              WordTile(word, onTap: _busy ? null : () => _answer(question, word)),
          ],
        ),
      ),
      const SizedBox(height: 26),
      AditokButton('I do not know', busy: _busy, onPressed: () => _answer(question, '')),
      const SizedBox(height: 10),
      AditokButton('Stop here and show my starting point', busy: _busy, onPressed: _finish),
      if (_problem != null) Note(_problem!),
    ],
  );
}
