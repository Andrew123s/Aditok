import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../engine/packs.dart';
import '../engine/voice.dart' show smallVoices, speakers;
import '../language.dart';
import '../parts.dart';
import '../session.dart';
import 'nav.dart';

/// Which voice Mara has, and which country she speaks like.
class VoiceScreen extends StatefulWidget {
  const VoiceScreen({super.key, required this.session});

  final Session session;

  @override
  State<VoiceScreen> createState() => _VoiceScreenState();
}

class _VoiceScreenState extends State<VoiceScreen> {
  String? _note;
  late final Future<List<Unit>> _units = widget.session.course();
  late String? _variety = widget.session.study.variety;

  Future<void> _try(Future<void> Function() work) async {
    try {
      await work();
      _note = null;
    } on ApiException catch (error) {
      _note = error.message;
    }
    if (mounted) setState(() {});
  }

  Future<void> _voice(int n) => _try(() async {
    final sentence = (await _units).first.example;
    await widget.session.setVoice(n);
    if (mounted) setState(() {});
    await widget.session.say(sentence);
  });

  Future<void> _region(String name) => _try(() async {
    await widget.session.setVariety(name);
    _variety = name;
  });

  /// A voice that arrives while this page is open brings its choices with it.
  @override
  Widget build(BuildContext context) =>
      ListenableBuilder(listenable: widget.session, builder: (context, _) => _page(context));

  Widget _page(BuildContext context) {
    final study = Speaking.of(context), session = widget.session;
    final varieties = study.varieties;
    return TaskPage(
      children: [
        const Headline('Voice and ', 'region', '.'),
        if (session.packs case final packs?) ...[
          const SubHeading('Downloads'),
          const Text(
            'These come once and then work without internet. Use Wi-Fi if your data is limited.',
          ),
          PackPanel(
            packs,
            voicePackOf(study.code),
            title: "Mara's voice",
            detail: smallVoices.containsKey(study.code)
                ? 'For ${study.name}. The other languages have a voice of their own.'
                : 'One voice for ${study.name} and most other languages.',
          ),
          if (earsPackOf(study.code) case final ears?)
            PackPanel(
              packs,
              ears,
              title: 'Closer listening',
              detail:
                  'Hears the endings that you really said, so that Mara notices more mistakes in '
                  'spoken ${study.name}. You can also talk to her without it.',
            ),
        ],
        if (session.can.speaks && !session.voiceMissing) ...[
          const SubHeading('Voice'),
          if (smallVoices.containsKey(study.code))
            Text('There is only one free voice for ${study.name} so far.')
          else ...[
            const Text(
              'Tap one to hear it. On a slow phone Mara uses the voice of the phone, and then this '
              'choice changes nothing.',
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var n = 0; n < speakers; n++)
                  Choice('Voice ${n + 1}', chosen: n == session.voice, onTap: () => _voice(n)),
              ],
            ),
          ],
        ],
        if (varieties.isNotEmpty) ...[
          const SubHeading('Region'),
          Text(
            'In conversations Mara uses the words and the forms of address of this region. The '
            'lessons follow ${varieties.first}, and the accent of her voice stays the same.',
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final name in varieties)
                Choice(
                  name,
                  chosen: name == (_variety ?? varieties.first),
                  onTap: () => _region(name),
                ),
            ],
          ),
        ],
        if (_note != null) Note(_note!),
      ],
    );
  }
}

/// One download: what it is for, how far it is, and what the learner can do with it.
class PackPanel extends StatelessWidget {
  const PackPanel(this.packs, this.pack, {super.key, required this.title, required this.detail});

  final Packs packs;
  final Pack pack;
  final String title, detail;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Panel(
      child: ListenableBuilder(
        listenable: packs,
        builder: (context, _) {
          final done = packs.progress(pack), problem = packs.problem(pack);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              Text(detail),
              const SizedBox(height: 12),
              if (done != null) ...[
                ProgressLine(
                  done: (done * 100).floor(),
                  total: 100,
                  label: '${(done * 100).floor()} percent downloaded',
                ),
                const SizedBox(height: 8),
                if (packs.unpacking)
                  const Text('Unpacking. This can take a minute.')
                else ...[
                  Text('${(done * 100).floor()} % of ${megabytes(pack.bytes)}'),
                  const SizedBox(height: 10),
                  AditokButton('Pause', onPressed: packs.stop),
                ],
              ] else if (packs.has(pack)) ...[
                const Text('On this phone.'),
                const SizedBox(height: 10),
                AditokButton('Remove it', onPressed: () => packs.remove(pack)),
              ] else ...[
                if (problem != null) ...[Text(problem), const SizedBox(height: 10)],
                AditokButton(
                  'Download, ${megabytes(pack.bytes)}',
                  look: ButtonLook.learn,
                  onPressed: packs.busy ? null : () => packs.fetch(pack),
                ),
              ],
            ],
          );
        },
      ),
    ),
  );
}

String megabytes(int bytes) => '${(bytes / 1e6).round()} MB';

class ReminderScreen extends StatefulWidget {
  const ReminderScreen({super.key, required this.session});

  final Session session;

  @override
  State<ReminderScreen> createState() => _ReminderScreenState();
}

class _ReminderScreenState extends State<ReminderScreen> {
  String? _note;

  Future<void> _set(int? hour) async {
    final fine = await widget.session.setReminder(hour);
    if (!mounted) return;
    setState(
      () => _note = fine
          ? null
          : 'This phone does not let Aditok remind you. Allow notifications for Aditok in the '
                'settings of the phone, then try again.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final now = widget.session.remindAt;
    return TaskPage(
      children: [
        const Headline('A daily ', 'reminder', '.'),
        const SizedBox(height: 10),
        const Text('One a day and no more. It can come a few minutes later than the full hour.'),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            Choice('Off', chosen: now == null, onTap: () => _set(null)),
            for (final hour in const [7, 8, 9, 12, 15, 17, 18, 19, 20, 21])
              Choice('$hour:00', chosen: hour == now, onTap: () => _set(hour)),
          ],
        ),
        if (_note != null) Note(_note!),
      ],
    );
  }
}
