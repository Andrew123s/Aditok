import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'keys.dart';
import 'path.dart';
import 'nav.dart';
import 'report.dart';
import 'talk.dart';

class SpeakScreen extends StatefulWidget {
  const SpeakScreen({super.key, required this.session});

  final Session session;

  @override
  State<SpeakScreen> createState() => _SpeakScreenState();
}

class _SpeakScreenState extends State<SpeakScreen> {
  late Future<(List<Scene>, List<PastTalk>, String)> _data = _load();

  Future<(List<Scene>, List<PastTalk>, String)> _load() async {
    final session = widget.session;
    final units = await session.course();
    final now = units.where((u) => u.state == 'current').firstOrNull ?? units.last;
    return (await session.scenes(), await session.talks(), now.scene);
  }

  @override
  Widget build(BuildContext context) => Loaded(
    future: _data,
    retry: () => setState(() => _data = _load()),
    builder: (context, data) {
      final (scenes, talks, current) = data;
      final p = Palette.of(context), nav = Nav.of(context), session = widget.session;
      final next = scenes.where((s) => s.key == current).firstOrNull ?? scenes.first;
      void talk(Scene scene) => nav.show(TalkScreen(session: session, scene: scene));
      return AreaPage(
        headline: (size) => Headline('Talk to ', 'Mara', '.', size: size, color: p.vermilionText),
        children: [
          if (!session.can.mara)
            NeedsKey(session: session)
          else ...[
            Panel(
              color: p.cobalt,
              raised: true,
              padding: const EdgeInsets.all(18),
              child: DefaultTextStyle.merge(
                style: const TextStyle(color: Palette.cream),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Goes with your unit',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 6),
                    Text(next.title, style: display(34, color: Palette.cream)),
                    const SizedBox(height: 8),
                    Text(next.goal),
                    const SizedBox(height: 16),
                    AditokButton(
                      'Start talking',
                      look: ButtonLook.onCobalt,
                      onPressed: () => talk(next),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
            IconRow(
              tile: const IconTile(Icons.add_rounded, color: Palette.ochre),
              title: 'Make your own scene',
              detail: 'Say what you want to rehearse, and Mara plays along',
              onTap: () => nav.show(OwnSceneScreen(session: session)),
            ),
            for (final group in {for (final s in scenes) s.group}) ...[
              SubHeading(group),
              Rows([
                for (final scene in scenes.where((s) => s.group == group))
                  IconRow(
                    tile: IconTile(
                      scene.readiness == 'ready' ? Icons.check_rounded : Icons.mic_none_rounded,
                      color: scene.readiness == 'ready' ? p.mint : p.rose,
                    ),
                    title: scene.title,
                    detail: scene.goal,
                    trailing: switch (scene.readiness) {
                      'ready' => Pill('Ready', color: p.mint),
                      'with help' => const Pill('With help'),
                      'not yet' => const Pill('Not yet'),
                      _ => null,
                    },
                    onTap: () => talk(scene),
                  ),
              ]),
            ],
            const SizedBox(height: 14),
            Text(
              'Ready means you reached the goal of the scene without a hint.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
          if (talks.isNotEmpty) ...[
            const SubHeading('Earlier conversations'),
            Rows([
              for (final talk in talks)
                IconRow(
                  tile: IconTile(Icons.history_rounded, color: p.lilac),
                  title: talk.title,
                  detail: '${longDate(talk.startedAt)}, ${length(talk.seconds)}',
                  trailing: talk.goalMet ? const Pill('Goal reached') : null,
                  onTap: () => nav.show(PastReport(session: session, id: talk.id)),
                ),
            ]),
          ],
        ],
      );
    },
  );
}
