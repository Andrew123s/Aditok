import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../language.dart';
import '../parts.dart';
import '../reminders.dart';
import '../session.dart';
import '../theme.dart';
import 'exchange.dart';
import 'keys.dart';
import 'languages.dart';
import 'nav.dart';
import 'together.dart';
import 'voice.dart';
import 'start.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key, required this.session});

  final Session session;

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  String? _note;
  bool _asking = false, _replacing = false, _busy = false;

  Future<void> _run(Future<String?> Function() work) async {
    setState(() {
      _busy = true;
      _note = null;
    });
    String? note;
    try {
      note = await work();
    } on ApiException catch (error) {
      note = error.message;
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _note = note;
      });
    }
  }

  void _change(String name, Object value) => _run(() async {
    await widget.session.change({name: value});
    return null;
  });

  Future<String?> _backUp() async {
    final day = DateTime.now().toIso8601String().substring(0, 10);
    final bytes = await widget.session.backup();
    final path = await FilePicker.saveFile(
      dialogTitle: 'Save your backup',
      fileName: 'aditok-$day.json',
      bytes: bytes,
    );
    return path == null ? null : 'Saved. The file holds everything except your AI keys.';
  }

  Future<String?> _restore() async {
    setState(() => _replacing = false);
    final chosen = await FilePicker.pickFiles();
    if (chosen.isEmpty) return null;
    await widget.session.restore(await chosen.single.readAsBytes());
    return 'Your backup is back.';
  }

  Future<String?> _delete() async {
    await widget.session.deleteAccount();
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context), nav = Nav.of(context);
    final session = widget.session, prefs = session.preferences;
    final study = Speaking.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    Widget toggle(String label, String name, bool on) =>
        Toggle(label: label, on: on, onChanged: _busy ? null : (value) => _change(name, value));
    Widget group(List<Widget> rows) =>
        Panel(padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4), child: Rows(rows));
    return AreaPage(
      headline: (size) => Headline('Yours to ', 'decide', '.', size: size),
      children: [
        if (_note != null) Padding(padding: const EdgeInsets.only(bottom: 14), child: Note(_note!)),
        const SubHeading('I am learning'),
        Panel(
          color: p.sky,
          raised: true,
          child: Column(
            children: [
              IconRow(
                tile: CodeTile(study, color: Palette.ochre),
                title: study.title,
                detail: study.level.isEmpty
                    ? null
                    : 'Level ${study.level}, ${levels[study.level]?.$1 ?? ''}',
              ),
              if (study.levels.isNotEmpty) ...[
                const SizedBox(height: 10),
                AditokButton(
                  'Change language or level',
                  look: ButtonLook.learn,
                  onPressed: () => nav.show(MyLanguages(session: session)),
                ),
              ],
            ],
          ),
        ),
        const SubHeading('Look'),
        group([
          Toggle(label: 'Dark mode', on: dark, onChanged: session.setDark),
          toggle('Show streaks', 'streaks_on', prefs.streaks),
          toggle('Show XP', 'xp_on', prefs.xp),
        ]),
        const SubHeading('Mara'),
        group([
          toggle('Speak slowly', 'slow_speech', prefs.slow),
          toggle('Hide the meaning at first', 'immersion', prefs.immersion),
          toggle('Keep what we say', 'keep_history', prefs.history),
          if (session.can.hears)
            Toggle(
              label: 'Hands free: listen and answer by itself',
              on: session.handsFree,
              onChanged: session.setHandsFree,
            ),
        ]),
        const SizedBox(height: 16),
        Text('Show corrections', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (value, label) in [
              (Corrections.immediate, 'While we talk'),
              (Corrections.important, 'Only sure ones'),
              (Corrections.end, 'After we talk'),
            ])
              Choice(
                label,
                chosen: prefs.corrections == value,
                onTap: () => _change('corrections', value.name),
              ),
          ],
        ),
        const SubHeading('More'),
        Rows([
          IconRow(
            tile: IconTile(Icons.flag_outlined, color: p.sky),
            title: 'My goal',
            detail: 'Minutes a day and an end date',
            onTap: () => nav.show(GoalScreen(session: session)),
          ),
          if (session.can.speaks || session.packs != null || study.varieties.isNotEmpty)
            IconRow(
              tile: IconTile(Icons.record_voice_over_outlined, color: p.rose),
              title: 'Voice and region',
              detail: study.variety ?? 'How Mara sounds and which country she speaks like',
              onTap: () => nav.show(VoiceScreen(session: session)),
            ),
          if (Reminders.possible)
            IconRow(
              tile: IconTile(Icons.notifications_none_rounded, color: p.mint),
              title: 'Daily reminder',
              detail: session.remindAt == null ? 'Off' : 'Around ${session.remindAt}:00',
              onTap: () => nav.show(ReminderScreen(session: session)),
            ),
          IconRow(
            tile: IconTile(Icons.psychology_outlined, color: p.lilac),
            title: 'What Mara remembers',
            detail: 'See it, add to it or remove it',
            onTap: () => nav.show(MemoryScreen(session: session)),
          ),
          if (session.usesOwnKeys)
            IconRow(
              tile: IconTile(Icons.key_outlined, color: Palette.ochre),
              title: 'AI keys',
              detail: session.can.mara ? 'Mara can talk' : 'Mara needs one to talk',
              onTap: () => nav.show(KeysScreen(session: session)),
            ),
          if (session.offersSync) ...[
            IconRow(
              tile: IconTile(Icons.devices_rounded, color: p.sky),
              title: 'Phone and computer',
              detail: 'The same progress on all your devices',
              onTap: () => nav.show(SyncScreen(session: session)),
            ),
            IconRow(
              tile: IconTile(Icons.group_outlined, color: p.rose),
              title: 'Friends',
              detail: 'Compare the points of the week',
              onTap: () => nav.show(FriendsScreen(session: session)),
            ),
            IconRow(
              tile: IconTile(Icons.forum_outlined, color: p.mint),
              title: 'Language exchange',
              detail: 'Write with somebody who learns your language',
              onTap: () => nav.show(ExchangeScreen(session: session)),
            ),
          ],
          IconRow(
            tile: IconTile(Icons.save_alt_rounded, color: p.sky),
            title: 'Save a backup',
            detail: 'Everything Aditok holds about you, in one file',
            onTap: _busy ? null : () => _run(_backUp),
          ),
          if (session.usesOwnKeys)
            IconRow(
              tile: IconTile(Icons.restore_rounded, color: p.mint),
              title: 'Bring back a backup',
              detail: 'Also moves your progress between phone and computer',
              onTap: _busy ? null : () => setState(() => _replacing = true),
            ),
          IconRow(
            tile: IconTile(Icons.delete_outline_rounded, color: p.rose),
            title: 'Delete my account',
            detail: 'Your answers and progress go with it',
            onTap: _busy ? null : () => setState(() => _asking = true),
          ),
        ]),
        if (_replacing)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Panel(
              color: p.rose,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'The backup replaces everything that is here now.',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 14),
                  AditokButton(
                    'Keep what is here',
                    onPressed: () => setState(() => _replacing = false),
                  ),
                  const SizedBox(height: 10),
                  AditokButton(
                    'Choose the file',
                    look: ButtonLook.speak,
                    busy: _busy,
                    onPressed: () => _run(_restore),
                  ),
                ],
              ),
            ),
          ),
        if (_asking)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Panel(
              color: p.rose,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Delete everything? This cannot be undone.',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 14),
                  AditokButton('Keep my account', onPressed: () => setState(() => _asking = false)),
                  const SizedBox(height: 10),
                  AditokButton(
                    'Delete for good',
                    look: ButtonLook.speak,
                    busy: _busy,
                    onPressed: () => _run(_delete),
                  ),
                ],
              ),
            ),
          ),
        const SubHeading('About'),
        Text(
          "Mara's voice is Supertonic 3 by Supertone (OpenRAIL-M). In Chinese it is Chaowen and in "
          'Swahili Lanfrica, both from Piper. For German her second pair of ears is FastConformer '
          'by NVIDIA (CC BY 4.0). All of them run on this device. What you say or '
          'write to Mara goes to the AI service whose key is set, and nowhere else.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}

class GoalScreen extends StatefulWidget {
  const GoalScreen({super.key, required this.session});

  final Session session;

  @override
  State<GoalScreen> createState() => _GoalScreenState();
}

class _GoalScreenState extends State<GoalScreen> {
  late Future<ProgressData> _now = widget.session.progress();
  String? _goal, _problem;
  int? _minutes;
  DateTime? _by;
  bool _read = false, _busy = false;

  Future<void> _save() async {
    setState(() => _busy = true);
    try {
      await widget.session.setGoal(goal: _goal!, minutes: _minutes!, by: _by);
      if (mounted) Navigator.of(context).pop();
    } on ApiException catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _problem = error.message;
        });
      }
    }
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final day = await showDatePicker(
      context: context,
      initialDate: _by ?? now.add(const Duration(days: 90)),
      firstDate: now.add(const Duration(days: 7)),
      lastDate: now.add(const Duration(days: 1500)),
    );
    if (day != null && mounted) setState(() => _by = day);
  }

  @override
  Widget build(BuildContext context) => TaskPage(
    children: [
      const Headline('Your ', 'goal', '.'),
      const SizedBox(height: 6),
      FutureBuilder(
        future: _now,
        builder: (context, found) {
          if (found.hasError) {
            return Problem(
              message: '${found.error}',
              retry: () => setState(() => _now = widget.session.progress()),
            );
          }
          final now = found.data;
          if (now == null) return const Text('Loading');
          if (!_read) {
            _read = true;
            _goal = now.goal.isEmpty ? Setup.goals.last : now.goal;
            _minutes = now.today.goal;
            _by = now.goalDate;
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SubHeading('Mostly for'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final goal in Setup.goals)
                    Choice(goal, chosen: goal == _goal, onTap: () => setState(() => _goal = goal)),
                ],
              ),
              const SubHeading('Each day'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final minutes in [5, 15, 30, 45, 60])
                    Choice(
                      '$minutes min',
                      chosen: minutes == _minutes,
                      onTap: () => setState(() => _minutes = minutes),
                    ),
                ],
              ),
              SubHeading('Finish ${now.level} by'),
              AditokButton(
                _by == null ? 'Choose a date, if you like' : longDate(_by!),
                onPressed: _pickDate,
              ),
              if (_by != null) ...[
                const SizedBox(height: 10),
                AditokButton('No date', onPressed: () => setState(() => _by = null)),
              ],
              const SizedBox(height: 26),
              AditokButton('Save', look: ButtonLook.learn, busy: _busy, onPressed: _save),
              if (_problem != null) Note(_problem!),
            ],
          );
        },
      ),
    ],
  );
}

class MemoryScreen extends StatefulWidget {
  const MemoryScreen({super.key, required this.session});

  final Session session;

  @override
  State<MemoryScreen> createState() => _MemoryScreenState();
}

class _MemoryScreenState extends State<MemoryScreen> {
  late Future<List<Memory>> _memories = widget.session.memories();
  final _text = TextEditingController();
  String? _problem;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _then(Future<void> Function() work) async {
    try {
      await work();
      if (!mounted) return;
      setState(() {
        _problem = null;
        _memories = widget.session.memories();
      });
    } on ApiException catch (error) {
      if (mounted) setState(() => _problem = error.message);
    }
  }

  Future<void> _add() async {
    final text = _text.text.trim();
    if (text.isEmpty) return;
    await _then(() => widget.session.remember(text));
    _text.clear();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return TaskPage(
      children: [
        const Headline('What Mara ', 'remembers', '.'),
        const SizedBox(height: 10),
        const Text('After a conversation she keeps up to three facts, so she can ask about them.'),
        const SizedBox(height: 16),
        FutureBuilder(
          future: _memories,
          builder: (context, found) {
            if (found.hasError) return Text('${found.error}');
            final memories = found.data;
            if (memories == null) return const Text('Loading');
            if (memories.isEmpty) return const Panel(child: Text('Nothing yet.'));
            return Rows([
              for (final memory in memories)
                IconRow(
                  tile: IconTile(Icons.psychology_outlined, color: p.lilac),
                  title: memory.text,
                  trailing: Tappable(
                    onTap: () => _then(() => widget.session.forget(memory.id)),
                    button: true,
                    label: 'Forget: ${memory.text}',
                    child: IconTile(Icons.close_rounded, color: p.rose),
                  ),
                ),
            ]);
          },
        ),
        const SubHeading('Tell her something'),
        TextField(
          controller: _text,
          maxLength: 300,
          decoration: field(p, 'I have a dog called Bello'),
          onSubmitted: (_) => _add(),
        ),
        const SizedBox(height: 10),
        AditokButton('Remember this', onPressed: _add),
        if (_problem != null) Note(_problem!),
      ],
    );
  }
}
