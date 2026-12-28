import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';
import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'nav.dart';

/// Shown where something needs an AI service and the server has no key for one.
class NeedsKey extends StatelessWidget {
  const NeedsKey({super.key, required this.session});

  final Session session;

  @override
  Widget build(BuildContext context) => Panel(
    raised: true,
    color: Palette.of(context).rose,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Mara needs a key first', style: display(24, color: Palette.of(context).ink)),
        const SizedBox(height: 8),
        Text(
          session.usesOwnKeys
              ? 'She thinks with a free AI service. Paste its key once and she can talk.'
              : 'The server has no key for an AI service yet.',
        ),
        const SizedBox(height: 14),
        AditokButton(
          session.usesOwnKeys ? 'Add the key' : 'Try again',
          look: ButtonLook.speak,
          onPressed: session.usesOwnKeys
              ? () => Nav.of(context).show(KeysScreen(session: session))
              : session.start,
        ),
      ],
    ),
  );
}

class KeysScreen extends StatefulWidget {
  const KeysScreen({super.key, required this.session});

  final Session session;

  @override
  State<KeysScreen> createState() => _KeysScreenState();
}

class _KeysScreenState extends State<KeysScreen> {
  late Future<Map<String, bool>> _keys = widget.session.keys();

  static String _seconds(Duration time) => '${(time.inMilliseconds / 1000).toStringAsFixed(1)} s';

  @override
  Widget build(BuildContext context) => TaskPage(
    children: [
      const Headline('Keys for the ', 'AI services', '.'),
      const SizedBox(height: 12),
      const Text('The keys stay on this device. They are sent only to the service they belong to.'),
      const SizedBox(height: 18),
      Loaded(
        future: _keys,
        retry: () => setState(() => _keys = widget.session.keys()),
        builder: (context, keys) => Column(
          children: [
            _Key(
              session: widget.session,
              service: 'groq',
              title: 'Groq',
              about:
                  'Needed for Mara, her corrections, writing feedback and the camera. Free, with '
                  'a daily limit. Sign in there, choose Create API Key, and copy it.',
              page: 'https://console.groq.com/keys',
              present: keys['groq'] ?? false,
            ),
            const SizedBox(height: 16),
            _Key(
              session: widget.session,
              service: 'google',
              title: 'Google, if you like',
              about:
                  'Used when Groq is slow or reaches its limit. With this key alone Mara talks, '
                  'but does not correct you. Make the key without billing. Google may '
                  'read and learn from what is sent on its free plan, so do not say anything '
                  'private.',
              page: 'https://aistudio.google.com/apikey',
              present: keys['google'] ?? false,
            ),
            if (widget.session.answerTook case final took?) ...[
              const SizedBox(height: 16),
              Text(
                'Mara needed ${_seconds(took)} for her last answer'
                '${switch (widget.session.voiceTook) {
                  final voice? => ' and ${_seconds(voice)} to start speaking',
                  null => '',
                }}.',
              ),
            ],
          ],
        ),
      ),
    ],
  );
}

class _Key extends StatefulWidget {
  const _Key({
    required this.session,
    required this.service,
    required this.title,
    required this.about,
    required this.page,
    required this.present,
  });

  final Session session;
  final String service, title, about, page;
  final bool present;

  @override
  State<_Key> createState() => _KeyState();
}

class _KeyState extends State<_Key> {
  final _text = TextEditingController();
  late bool _present = widget.present;
  bool _busy = false;
  String? _note;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _get() async {
    if (!await launchUrl(Uri.parse(widget.page), mode: LaunchMode.externalApplication) && mounted) {
      setState(() => _note = 'Open ${widget.page} in your browser.');
    }
  }

  Future<void> _save(String key) async {
    if (key.isEmpty && !_present) {
      setState(() => _note = 'Paste the key first.');
      return;
    }
    setState(() => _busy = true);
    String note;
    try {
      await widget.session.setKey(widget.service, key);
      _present = key.isNotEmpty;
      _text.clear();
      note = _present ? 'The key works and is saved.' : 'The key is removed.';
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

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(widget.title, style: display(22, color: p.ink)),
              ),
              Pill(_present ? 'Saved' : 'No key', color: _present ? p.mint : null),
            ],
          ),
          const SizedBox(height: 6),
          Text(widget.about),
          const SizedBox(height: 12),
          if (!_present) ...[
            AditokButton('Get a free key', onPressed: _get),
            const SizedBox(height: 10),
          ],
          TextField(
            controller: _text,
            obscureText: true,
            decoration: field(p, 'Paste the key here'),
            onSubmitted: (text) => _save(text.trim()),
          ),
          const SizedBox(height: 10),
          AditokButton(
            'Save and test',
            look: ButtonLook.learn,
            busy: _busy,
            onPressed: () => _save(_text.text.trim()),
          ),
          if (_present) ...[
            const SizedBox(height: 10),
            AditokButton('Remove this key', onPressed: _busy ? null : () => _save('')),
          ],
          if (_note != null) Note(_note!),
        ],
      ),
    );
  }
}
