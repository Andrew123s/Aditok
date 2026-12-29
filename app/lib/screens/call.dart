import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../line.dart';
import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'nav.dart';

/// A call with a partner of the exchange. Closes with true if the learner wants to block or report.
class CallScreen extends StatefulWidget {
  const CallScreen({
    super.key,
    required this.session,
    required this.person,
    required this.video,
    required this.answer,
  });

  final Session session;
  final Person person;

  /// The learner's own camera is on from the beginning.
  final bool video;

  /// The partner is calling. Otherwise the learner calls.
  final bool answer;

  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen> {
  static const _longest = Duration(minutes: 30), _often = Duration(seconds: 4);

  late final CallLine _line = widget.session.newLine!();
  late final _life = AppLifecycleListener(onHide: _hidden);
  Timer? _looking, _ticking;
  bool _ready = false, _over = false, _met = false, _switching = false;
  int _seconds = 0;
  String? _note;

  String get _name => widget.person.name;

  @override
  void initState() {
    super.initState();
    _life;
    _line.addListener(_changed);
    unawaited(_begin());
  }

  @override
  void dispose() {
    _life.dispose();
    _line.removeListener(_changed);
    // Whatever closes the page also ends the call, for both.
    if (!_over) _leave();
    super.dispose();
  }

  Future<void> _begin() async {
    try {
      await widget.session.sounds.stop();
      final ring = await widget.session.call(
        widget.person.id,
        video: widget.video,
        answer: widget.answer,
      );
      if (_over) {
        // Hung up before the call existed. It must not ring now.
        widget.session.hangUp(widget.person.id).ignore();
        return;
      }
      await _line.connect(ring.url, ring.ticket);
      if (_over || !mounted) return;
      setState(() => _ready = true);
      _looking = Timer.periodic(_often, (_) => _look());
      _ticking = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
      await _switch(() => _line.setMicrophone(true));
      if (widget.video && !_over) await _switch(() => _line.setCamera(true));
    } on LineProblem catch (problem) {
      _end(problem.message);
    } on ApiException catch (error) {
      _end(error.message);
    }
  }

  void _changed() {
    if (!mounted || _over) return;
    setState(() => _met = _met || _line.together);
    if (_line.lost) _end('The connection was lost.');
  }

  void _tick() {
    if (!_line.together) return;
    setState(() => _seconds++);
    if (_seconds >= _longest.inSeconds) {
      _end('A call can be 30 minutes long, so that the free minutes last for everybody.');
    }
  }

  /// Asks whether the other one said no, hung up or ended the chat.
  Future<void> _look() async {
    try {
      final going = await widget.session.callWith(widget.person.id);
      if (going == null) _end(_met ? 'The call is over.' : '$_name did not answer.');
    } on ApiException catch (error) {
      // Without internet for a moment the call itself may go on.
      if (error.code == 'partner_gone') _end('The call is over.');
    }
  }

  void _leave() {
    _over = true;
    _looking?.cancel();
    _ticking?.cancel();
    unawaited(_line.hangUp());
    widget.session.hangUp(widget.person.id).ignore();
  }

  /// Ends the call and says why.
  void _end(String why) {
    if (_over) return;
    _leave();
    if (mounted) setState(() => _note = why);
  }

  void _close({bool report = false}) {
    if (!_over) _leave();
    Navigator.of(context).pop(report);
  }

  Future<void> _switch(Future<void> Function() work) async {
    if (mounted) setState(() => _switching = true);
    String? problem;
    try {
      await work();
    } on LineProblem catch (error) {
      problem = error.message;
    }
    if (mounted && !_over) {
      setState(() {
        _switching = false;
        _note = problem;
      });
    }
  }

  /// Nobody should be seen while they look at something else.
  void _hidden() {
    if (_over || !_line.camera) return;
    unawaited(_switch(() => _line.setCamera(false)));
  }

  String get _state {
    if (_over) return 'Call over';
    if (!_ready) return 'Connecting';
    if (_line.searching) return 'Looking for the connection';
    if (_line.together) {
      return '${_seconds ~/ 60}:${'${_seconds % 60}'.padLeft(2, '0')} of 30:00';
    }
    return _met
        ? 'Waiting for $_name'
        : widget.answer
        ? 'Connecting'
        : 'Calling $_name';
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context), small = Theme.of(context).textTheme.bodySmall;
    final theirs = _over ? null : _line.partnerPicture, mine = _over ? null : _line.myPicture;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: display(24, color: p.ink),
                            ),
                            Text(_state, style: small),
                          ],
                        ),
                      ),
                      Tappable(
                        onTap: () => _close(report: true),
                        button: true,
                        label: 'Hang up and block or report',
                        radius: 13,
                        child: IconTile(Icons.shield_outlined, color: p.rose),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: Container(
                            clipBehavior: Clip.antiAlias,
                            decoration: BoxDecoration(
                              color: theirs == null ? p.lilac : const Color(0xFF14110D),
                              border: Border.all(color: p.ink, width: 2),
                              borderRadius: BorderRadius.circular(18),
                            ),
                            child:
                                theirs ??
                                Center(child: Icon(Icons.person_rounded, size: 96, color: p.ink)),
                          ),
                        ),
                        if (mine != null)
                          Positioned(
                            right: 12,
                            bottom: 12,
                            width: 104,
                            height: 140,
                            child: Semantics(
                              label: 'What your camera shows',
                              child: Container(
                                clipBehavior: Clip.antiAlias,
                                decoration: BoxDecoration(
                                  color: const Color(0xFF14110D),
                                  border: Border.all(color: p.ink, width: 2),
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                child: mine,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (_note != null)
                    Padding(padding: const EdgeInsets.only(top: 12), child: Note(_note!)),
                  const SizedBox(height: 14),
                  if (_over)
                    AditokButton('Back to the chat', look: ButtonLook.learn, onPressed: _close)
                  else
                    _buttons(p),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buttons(Palette p) {
    final free = _ready && !_switching;
    return Wrap(
      spacing: 14,
      runSpacing: 10,
      alignment: WrapAlignment.center,
      children: [
        RoundButton(
          _line.microphone ? Icons.mic_rounded : Icons.mic_off_rounded,
          label: _line.microphone ? 'Turn the microphone off' : 'Turn the microphone on',
          size: 56,
          onTap: free ? () => _switch(() => _line.setMicrophone(!_line.microphone)) : null,
        ),
        RoundButton(
          _line.camera ? Icons.videocam_rounded : Icons.videocam_off_rounded,
          label: _line.camera ? 'Turn the camera off' : 'Turn the camera on',
          size: 56,
          onTap: free ? () => _switch(() => _line.setCamera(!_line.camera)) : null,
        ),
        if (_line.camera && Theme.of(context).platform == TargetPlatform.android)
          RoundButton(
            Icons.cameraswitch_rounded,
            label: 'Use the other camera',
            size: 56,
            onTap: free ? () => _switch(_line.turnCamera) : null,
          ),
        RoundButton(
          Icons.call_end_rounded,
          label: 'Hang up',
          size: 56,
          color: Palette.vermilion,
          onTap: _close,
        ),
      ],
    );
  }
}
