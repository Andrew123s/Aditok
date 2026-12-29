import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'nav.dart';

class ProgressScreen extends StatefulWidget {
  const ProgressScreen({super.key, required this.session});

  final Session session;

  @override
  State<ProgressScreen> createState() => _ProgressScreenState();
}

class _ProgressScreenState extends State<ProgressScreen> {
  late Future<ProgressData> _data = widget.session.progress();

  @override
  Widget build(BuildContext context) => Loaded(
    future: _data,
    retry: () => setState(() => _data = widget.session.progress()),
    builder: (context, data) {
      final p = Palette.of(context), prefs = widget.session.preferences;
      final text = Theme.of(context).textTheme;
      return AreaPage(
        corner: Area.profile,
        headline: (size) => Headline('What you have ', 'done', '.', size: size, color: p.tealText),
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              Pill(
                '${data.today.minutes} of ${data.today.goal} minutes today',
                color: data.today.minutes >= data.today.goal ? p.mint : null,
              ),
              if (prefs.streaks) Pill('${count(data.today.streak, 'day')} in a row'),
              if (prefs.xp) Pill('${data.today.xp} XP'),
            ],
          ),
          const SizedBox(height: 18),
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Minutes this week', style: display(20, color: p.ink)),
                const SizedBox(height: 12),
                _Week(week: data.week, goal: data.today.goal),
                if (prefs.streaks) ...[
                  const SizedBox(height: 10),
                  Text('Two days off in a week do not break a streak.', style: text.bodySmall),
                ],
              ],
            ),
          ),
          const SizedBox(height: 18),
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Six skills', style: display(20, color: p.ink)),
                const SizedBox(height: 4),
                Text(
                  'How much of your recent practice was right. A wide bar means Aditok is less sure.',
                  style: text.bodySmall,
                ),
                const SizedBox(height: 10),
                for (final skill in data.skills) _SkillRow(skill),
                const SizedBox(height: 8),
                Text(
                  'Pronunciation: ${count(data.recordings, 'recording')} compared. It has no '
                  'score.',
                  style: text.bodySmall,
                ),
              ],
            ),
          ),
          if (data.weak.isNotEmpty) ...[
            const SubHeading('Still loose'),
            for (final name in data.weak) Text(name, style: text.titleMedium),
          ],
          SubHeading('Your road through ${data.level}'),
          ProgressLine(
            done: data.lessonsDone,
            total: data.lessonsTotal,
            label: '${data.lessonsDone} of ${data.lessonsTotal} lessons finished',
          ),
          const SizedBox(height: 8),
          Text('${data.lessonsDone} of ${data.lessonsTotal} lessons finished'),
          const SizedBox(height: 6),
          Text(_road(data)),
          const SizedBox(height: 4),
          Text('These dates are estimates. Aditok is not an official exam.', style: text.bodySmall),
          const SubHeading('Last 30 days'),
          Text(
            '${count(data.monthDays, 'day')} with ${count(data.monthMinutes, 'minute')} of '
            'practice, ${count(data.monthTalks, 'conversation')} and '
            '${count(data.monthReviews, 'word')} reviewed.',
          ),
          const SubHeading('Challenges'),
          Rows([for (final c in data.challenges) _Goal(c)]),
          const SubHeading('Achievements'),
          Rows([for (final c in data.achievements) _Goal(c)]),
        ],
      );
    },
  );

  String _road(ProgressData d) {
    final goal = d.endAtGoal, pace = d.endAtPace;
    return [
      if (goal != null) 'With ${d.today.goal} minutes a day you finish around ${longDate(goal)}.',
      pace == null
          ? 'After a few days of practice this also shows a date at your real pace.'
          : 'At your pace of the last two weeks it is around ${longDate(pace)}.',
      if (d.goalDate != null && d.minutesNeeded != null)
        'To be done by ${longDate(d.goalDate!)} you need about ${d.minutesNeeded} minutes a day.',
    ].join(' ');
  }
}

class _Week extends StatelessWidget {
  const _Week({required this.week, required this.goal});

  final List<({DateTime day, int minutes})> week;
  final int goal;

  static const _names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final most = week.fold(goal, (most, d) => d.minutes > most ? d.minutes : most);
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.2,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (final (n, d) in week.indexed) ...[
            if (n > 0) const SizedBox(width: 8),
            Expanded(
              child: Semantics(
                label: '${_names[d.day.weekday - 1]}: ${count(d.minutes, 'minute')}',
                excludeSemantics: true,
                child: Column(
                  children: [
                    Text('${d.minutes}', style: const TextStyle(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 4),
                    Container(
                      height: 6 + 84 * d.minutes / most,
                      decoration: BoxDecoration(
                        color: d.minutes >= goal
                            ? p.mint
                            : d.minutes > 0
                            ? p.sky
                            : p.paper,
                        border: Border.all(color: p.ink, width: 2),
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(_names[d.day.weekday - 1], style: const TextStyle(fontSize: 13)),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _SkillRow extends StatelessWidget {
  const _SkillRow(this.skill);

  final Skill skill;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final name = '${skill.name[0].toUpperCase()}${skill.name.substring(1)}';
    final right = skill.right;
    return Semantics(
      label: right == null
          ? '$name: not enough answers yet'
          : '$name: ${(right * 100).round()} percent right',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            SizedBox(
              width: 104,
              child: Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
            Expanded(
              child: right == null
                  ? Text('Not enough answers yet', style: Theme.of(context).textTheme.bodySmall)
                  : LayoutBuilder(
                      builder: (context, box) {
                        final size = (box.maxWidth * skill.unsure * .4).clamp(16.0, box.maxWidth);
                        final left = (box.maxWidth * right - size / 2).clamp(
                          0.0,
                          box.maxWidth - size,
                        );
                        return Stack(
                          alignment: Alignment.centerLeft,
                          children: [
                            Container(height: 2, color: p.dash),
                            Container(
                              margin: EdgeInsets.only(left: left),
                              width: size,
                              height: 16,
                              decoration: BoxDecoration(
                                color: right >= .8 ? p.mint : p.sky,
                                border: Border.all(color: p.ink, width: 2),
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
            ),
            const SizedBox(width: 10),
            SizedBox(
              width: 48,
              child: Text(
                right == null ? '' : '${(right * 100).round()}%',
                textAlign: TextAlign.end,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Goal extends StatelessWidget {
  const _Goal(this.goal);

  final Challenge goal;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final reached = goal.done >= goal.of;
    return IconRow(
      tile: IconTile(
        reached ? Icons.check_rounded : Icons.flag_outlined,
        color: reached ? p.mint : p.paper,
      ),
      title: goal.title,
      detail: goal.period.isEmpty ? null : goal.period,
      trailing: Pill(
        reached ? 'Done' : '${goal.done} of ${goal.of}',
        color: reached ? p.mint : null,
      ),
    );
  }
}
