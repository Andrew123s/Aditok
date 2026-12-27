import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'corrections.dart';
import 'nav.dart';

/// Opens the report of an earlier conversation.
class PastReport extends StatefulWidget {
  const PastReport({super.key, required this.session, required this.id});

  final Session session;
  final String id;

  @override
  State<PastReport> createState() => _PastReportState();
}

class _PastReportState extends State<PastReport> {
  late Future<Report> _report = widget.session.report(widget.id);

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Loaded(
        future: _report,
        retry: () => setState(() => _report = widget.session.report(widget.id)),
        builder: (context, report) => ReportScreen(session: widget.session, report: report),
      ),
    ),
  );
}

class ReportScreen extends StatefulWidget {
  const ReportScreen({super.key, required this.session, required this.report});

  final Session session;
  final Report report;

  @override
  State<ReportScreen> createState() => _ReportScreenState();
}

class _ReportScreenState extends State<ReportScreen> {
  final _saved = <String>{};
  String? _problem;

  Future<void> _try(Future<void> Function() work) async {
    try {
      await work();
    } on ApiException catch (error) {
      if (mounted) setState(() => _problem = error.message);
    }
  }

  Future<void> _save(Line word) => _try(() async {
    await widget.session.saveWord(word.german, word.english, 'mara');
    if (mounted) setState(() => _saved.add(word.german));
  });

  Future<void> _delete() => _try(() async {
    await widget.session.deleteTalk(widget.report.id);
    if (mounted) Navigator.of(context).pop();
  });

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context), r = widget.report;
    final small = Theme.of(context).textTheme.bodySmall;
    final corrections = [for (final turn in r.turns) ...turn.corrections];
    return TaskPage(
      foot: AditokButton(
        'Done',
        look: ButtonLook.learn,
        onPressed: () => Navigator.of(context).pop(),
      ),
      children: [
        Text('${r.title}, ${length(r.seconds)} with Mara', style: small),
        const SizedBox(height: 6),
        r.goalMet
            ? Headline('You ', 'reached', ' the goal.', color: p.tealText)
            : Headline('The goal is still ', 'open', '.', color: p.vermilionText),
        const SizedBox(height: 8),
        Text(r.goal),
        if (r.wentWell.isNotEmpty) ...[
          const SizedBox(height: 16),
          Panel(color: p.mint, child: Text(r.wentWell)),
        ],
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            Pill('${count(r.wordsSaid, 'word')} said'),
            Pill('${r.differentWords} different'),
            if (r.pace != null) Pill('${r.pace} words a minute'),
            Pill(r.helpUsed == 0 ? 'No hints' : count(r.helpUsed, 'hint')),
          ],
        ),
        if (corrections.isNotEmpty) ...[
          const SubHeading('Still loose'),
          for (final correction in corrections)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Panel(child: CorrectionText(correction, size: 22)),
            ),
        ],
        if (r.words.isNotEmpty) ...[
          const SubHeading('Words Mara used'),
          Rows([
            for (final word in r.words)
              IconRow(
                tile: RoundButton(
                  Icons.volume_up_rounded,
                  size: 44,
                  label: 'Hear ${word.german}',
                  onTap: () => _try(() => widget.session.say(word.german)),
                ),
                title: word.german,
                detail: word.english,
                trailing: _saved.contains(word.german)
                    ? Pill('In your Library', color: p.mint)
                    : const Pill('Save'),
                onTap: _saved.contains(word.german) ? null : () => _save(word),
              ),
          ]),
        ],
        if (r.nextStep.isNotEmpty) ...[const SubHeading('Next time'), Text(r.nextStep)],
        if (_problem != null) Note(_problem!),
        if (r.turns.isNotEmpty) ...[
          const SubHeading('What you both said'),
          for (final turn in r.turns)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(turn.mara ? 'Mara' : 'You', style: small),
                  Text(
                    turn.text,
                    locale: german,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  if (turn.english.isNotEmpty) Text(turn.english, style: small),
                ],
              ),
            ),
        ],
        const SizedBox(height: 16),
        AditokButton('Delete this conversation', onPressed: _delete),
      ],
    );
  }
}
