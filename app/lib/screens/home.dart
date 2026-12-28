import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../engine/packs.dart';
import '../language.dart';
import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'nav.dart';
import 'placement.dart';
import 'voice.dart';

String greeting(DateTime now) => switch (now.hour) {
  >= 4 && < 12 => 'Good morning',
  >= 12 && < 18 => 'Good afternoon',
  _ => 'Good evening',
};

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.session});

  final Session session;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late Future<HomeData> _data = widget.session.home();

  @override
  Widget build(BuildContext context) => Loaded(
    future: _data,
    retry: () => setState(() => _data = widget.session.home()),
    builder: (context, data) {
      final p = Palette.of(context);
      final nav = Nav.of(context), wide = nav.wide;
      final prefs = widget.session.preferences, today = data.today;
      final study = Speaking.of(context);
      return AreaPage(
        headline: (size) => Headline(
          '${greeting(DateTime.now())}, ${widget.session.name}. Ready to ',
          'speak',
          '?',
          size: size,
          color: p.vermilionText,
        ),
        children: [
          Panel(
            color: p.cobalt,
            raised: true,
            padding: EdgeInsets.all(wide ? 32 : 18),
            child: DefaultTextStyle.merge(
              style: const TextStyle(color: Palette.cream),
              child: _main(data),
            ),
          ),
          const SizedBox(height: 26),
          Text('Today', style: display(22, color: p.ink)),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              Pill(
                '${today.minutes} of ${today.goal} minutes',
                color: today.minutes >= today.goal ? p.mint : null,
              ),
              if (prefs.streaks && today.streak > 0) Pill('${count(today.streak, 'day')} in a row'),
              if (prefs.xp && today.xp > 0) Pill('${today.xp} XP'),
            ],
          ),
          const SizedBox(height: 8),
          Rows([
            if (data.missed != null && data.next != null)
              IconRow(
                tile: IconTile(Icons.menu_book_outlined, color: p.sky),
                title: data.next!.title,
                detail: _left(data.next!),
                trailing: Text(
                  '${data.next!.minutes} min',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                onTap: () => nav.startLesson(data.next!.id),
              ),
            if (data.wordsDue > 0)
              IconRow(
                tile: IconTile(Icons.layers_outlined, color: p.mint),
                title: 'Review ${count(data.wordsDue, 'word')}',
                detail: 'Just before you would forget them',
                onTap: () => nav.open(Area.library),
              ),
            IconRow(
              tile: IconTile(Icons.mic_none_rounded, color: p.rose),
              title: 'Talk to Mara',
              detail: 'Choose a scene and speak ${study.name}',
              onTap: () => nav.open(Area.speak),
            ),
            if (widget.session.voiceMissing)
              IconRow(
                tile: IconTile(Icons.record_voice_over_outlined, color: p.lilac),
                title: "Get Mara's voice",
                detail:
                    '${megabytes(voicePackOf(study.code).bytes)}, once. '
                    '${widget.session.can.speaks ? 'Until then your phone reads aloud' : 'Until then the lessons are silent'}',
                onTap: () => nav.show(VoiceScreen(session: widget.session)),
              ),
            if (data.lessonsDone == 0)
              IconRow(
                tile: IconTile(Icons.signpost_outlined, color: p.lilac),
                title: 'Know some ${study.name} already?',
                detail: 'Find the unit to start with',
                onTap: () => nav.show(PlacementScreen(session: widget.session)),
              ),
          ]),
          const SizedBox(height: 26),
          Text('Your ${study.name} ${data.level} so far', style: display(22, color: p.ink)),
          const SizedBox(height: 12),
          ProgressLine(
            done: data.lessonsDone,
            total: data.lessonsTotal,
            label: '${data.lessonsDone} of ${data.lessonsTotal} lessons finished',
          ),
          const SizedBox(height: 8),
          Text('${data.lessonsDone} of ${data.lessonsTotal} lessons finished'),
        ],
      );
    },
  );

  String _left(NextLesson next) =>
      next.exercisesLeft == 1 ? '1 exercise left' : '${next.exercisesLeft} exercises left';

  Widget _main(HomeData data) {
    final nav = Nav.of(context), wide = nav.wide;
    Widget button(String label, VoidCallback onPressed) => Align(
      alignment: Alignment.centerLeft,
      child: SizedBox(
        width: wide ? 260 : double.infinity,
        child: AditokButton(label, look: ButtonLook.onCobalt, onPressed: onPressed),
      ),
    );
    final missed = data.missed, next = data.next;
    final List<Widget> lines;
    if (missed != null) {
      final times = missed.timesThisWeek;
      lines = [
        const Text('Last time you wrote', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        GapSentence(
          before: missed.before,
          after: missed.after,
          size: wide ? 62 : 38,
          color: Palette.cream,
        ),
        const SizedBox(height: 14),
        Text.rich(
          TextSpan(
            children: [
              const TextSpan(
                text: 'Why this: ',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              TextSpan(
                text: times > 1
                    ? 'this pattern went wrong $times times this week.'
                    : 'one part was not right yet.',
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        button(
          'Start, ${missed.minutes} minutes',
          () => nav.startLesson(missed.lessonId, first: missed.activityId),
        ),
      ];
    } else if (next != null) {
      lines = [
        const Text('Your next lesson', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        Text(next.title, style: display(wide ? 52 : 36, color: Palette.cream)),
        const SizedBox(height: 10),
        Text(_left(next)),
        const SizedBox(height: 16),
        button('Start, ${next.minutes} minutes', () => nav.startLesson(next.id)),
      ];
    } else {
      lines = [
        Text('Every lesson finished', style: display(wide ? 52 : 36, color: Palette.cream)),
        const SizedBox(height: 10),
        const Text(
          'That is the whole course. You can repeat any lesson, or learn another language.',
        ),
        const SizedBox(height: 16),
        button('Choose a lesson', () => nav.open(Area.learn)),
      ];
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: lines);
  }
}
