import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'languages.dart';
import 'together.dart';

/// Keeps a page readable on wide windows and scrollable on short ones.
class NarrowPage extends StatelessWidget {
  const NarrowPage({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: LayoutBuilder(
        builder: (context, box) => SingleChildScrollView(
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: 480, minHeight: box.maxHeight),
              child: IntrinsicHeight(
                child: Padding(padding: const EdgeInsets.fromLTRB(20, 28, 20, 24), child: child),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class Welcome extends StatelessWidget {
  const Welcome({super.key, required this.session});

  final Session session;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return NarrowPage(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Logo(size: 76),
          const SizedBox(height: 40),
          const Headline('Say it in ', 'any', ' language.', size: 50),
          const SizedBox(height: 18),
          Text(
            'Lessons that remember what you missed, in sixteen languages and at every level.',
            style: Theme.of(context).textTheme.bodyLarge!.copyWith(fontSize: 17),
          ),
          const SizedBox(height: 22),
          Panel(
            child: Column(
              children: [
                IconRow(
                  tile: IconTile(Icons.lock_open_rounded, color: p.mint),
                  title: 'Free, all of it',
                  detail: 'No subscription and no premium level',
                ),
                const DashedLine(),
                const IconRow(
                  tile: IconTile(Icons.block_rounded, color: Palette.ochre),
                  title: 'No ads in lessons',
                  detail: 'Nothing interrupts a sentence',
                ),
              ],
            ),
          ),
          const Spacer(),
          const SizedBox(height: 28),
          AditokButton(
            'Choose a language',
            look: ButtonLook.speak,
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => LanguageScreen(
                  session: session,
                  then: (context, start) => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => Setup(session: session, start: start),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (session.offersSync) ...[
            const SizedBox(height: 10),
            AditokButton(
              'I already use Aditok',
              onPressed: () =>
                  Navigator.of(context)
                      .push(MaterialPageRoute<void>(builder: (_) => JoinScreen(session: session))),
            ),
          ],
        ],
      ),
    );
  }
}

class Setup extends StatefulWidget {
  const Setup({super.key, required this.session, required this.start});

  static const goals = [
    'University',
    'Work',
    'Living abroad',
    'An exam',
    'Travel',
    'Family',
    'Curiosity',
  ];

  final Session session;
  final Start start;

  @override
  State<Setup> createState() => _SetupState();
}

class _SetupState extends State<Setup> {
  final _name = TextEditingController();
  String _goal = Setup.goals.last;
  int _minutes = 15;
  bool _oldEnough = false, _busy = false;
  String? _problem;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _join() async {
    final name = _name.text.trim();
    if (name.isEmpty || !_oldEnough) {
      setState(
        () => _problem = name.isEmpty
            ? 'Tell Aditok what to call you.'
            : 'Aditok is for people aged 16 and over. Please confirm your age.',
      );
      return;
    }
    setState(() {
      _busy = true;
      _problem = null;
    });
    final navigator = Navigator.of(context);
    try {
      await widget.session.join(
        name: name,
        goal: _goal,
        minutes: _minutes,
        study: widget.start.study,
        level: widget.start.level,
      );
      navigator.popUntil((route) => route.isFirst);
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
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    Widget title(String text) => Padding(
      padding: const EdgeInsets.only(top: 20, bottom: 10),
      child: Text(text, style: display(19, color: p.ink)),
    );
    return NarrowPage(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Headline('What is your ${widget.start.study.name} ', 'for', '?', size: 36),
          title('Call me'),
          TextField(
            controller: _name,
            maxLength: 60,
            textInputAction: TextInputAction.done,
            decoration: field(p, 'Your name'),
          ),
          title('Mostly for'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final goal in Setup.goals)
                Choice(goal, chosen: goal == _goal, onTap: () => setState(() => _goal = goal)),
            ],
          ),
          title('Each day'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final minutes in [5, 15, 30])
                Choice(
                  '$minutes min',
                  chosen: minutes == _minutes,
                  onTap: () => setState(() => _minutes = minutes),
                ),
            ],
          ),
          const SizedBox(height: 16),
          Toggle(
            label: 'I am 16 or older',
            on: _oldEnough,
            onChanged: (value) => setState(() => _oldEnough = value),
          ),
          const Spacer(),
          const SizedBox(height: 16),
          if (_problem != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Semantics(
                liveRegion: true,
                child: Panel(color: p.rose, radius: 16, child: Text(_problem!)),
              ),
            ),
          AditokButton('Start learning', look: ButtonLook.learn, busy: _busy, onPressed: _join),
        ],
      ),
    );
  }
}
