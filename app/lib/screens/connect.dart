import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'start.dart';

/// Asks a phone where the learner's computer is.
class Connect extends StatefulWidget {
  const Connect({super.key, required this.session});

  final Session session;

  @override
  State<Connect> createState() => _ConnectState();
}

class _ConnectState extends State<Connect> {
  final _address = TextEditingController();
  bool _busy = false;
  String? _problem;

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      await widget.session.connect(_address.text);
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
    return NarrowPage(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Logo(size: 76),
          const SizedBox(height: 32),
          const Headline('Connect to your ', 'computer', '.', size: 38),
          const SizedBox(height: 18),
          const Text(
            'This test version gets its lessons from Aditok on your computer. Open it there, go to '
            'Profile and choose Use it on my phone. Then type the address it shows.',
          ),
          const SizedBox(height: 22),
          TextField(
            controller: _address,
            keyboardType: TextInputType.url,
            autocorrect: false,
            textInputAction: TextInputAction.go,
            onSubmitted: (_) => _busy ? null : _connect(),
            decoration: field(p, 'For example 192.168.0.10:8317'),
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
          AditokButton('Connect', look: ButtonLook.learn, busy: _busy, onPressed: _connect),
        ],
      ),
    );
  }
}
