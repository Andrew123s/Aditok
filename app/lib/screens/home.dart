import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'shell.dart';

typedef StartLesson = void Function(String id, {String? first});

String greeting(DateTime now) => switch (now.hour) {
  >= 4 && < 12 => 'Good morning',
  >= 12 && < 18 => 'Good afternoon',
  _ => 'Good evening',
};

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.session,
    required this.wide,
    required this.startLesson,
    required this.openLearn,
  });

  final Session session;
  final bool wide;
  final StartLesson startLesson;
  final VoidCallback openLearn;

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
      final wide = widget.wide;
      return AreaPage(
        wide: wide,
        children: [
          Headline(
            '${greeting(DateTime.now())}, ${widget.session.name}. Ready to ',
            'learn',
            '?',
            size: wide ? 46 : 32,
            color: p.vermilionText,
          ),
          SizedBox(height: wide ? 28 : 16),
          Panel(
            color: p.cobalt,
            raised: true,
            padding: EdgeInsets.all(wide ? 32 : 18),
            child: DefaultTextStyle.merge(
              style: const TextStyle(color: Palette.cream),
              child: _main(data),
            ),
          ),
          const SizedBox(height: 30),
          if (data.missed != null && data.next != null) ...[
            Text('After that', style: display(22, color: p.ink)),
            const SizedBox(height: 4),
            IconRow(
              tile: IconTile(Icons.menu_book_outlined, color: p.sky),
              title: data.next!.title,
              detail: _left(data.next!),
              trailing: Text(
                '${data.next!.minutes} min',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              onTap: () => widget.startLesson(data.next!.id),
            ),
            const SizedBox(height: 22),
          ],
          Text('Your German so far', style: display(22, color: p.ink)),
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
    final wide = widget.wide;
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
          () => widget.startLesson(missed.lessonId, first: missed.activityId),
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
        button('Start, ${next.minutes} minutes', () => widget.startLesson(next.id)),
      ];
    } else {
      lines = [
        Text('Every lesson finished', style: display(wide ? 52 : 36, color: Palette.cream)),
        const SizedBox(height: 10),
        const Text('More lessons are being written. You can repeat any of these.'),
        const SizedBox(height: 16),
        button('Choose a lesson', widget.openLearn),
      ];
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: lines);
  }
}
