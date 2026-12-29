import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../language.dart';
import '../parts.dart';
import '../session.dart';
import '../sound.dart';
import '../theme.dart';
import 'corrections.dart';
import 'nav.dart';
import 'report.dart';
import 'words.dart';

enum _Now { starting, mara, ready, listening, thinking, ending }

/// A conversation. The screen is split between Mara and the learner, and whoever speaks gets
/// more of it.
class TalkScreen extends StatefulWidget {
  const TalkScreen({super.key, required this.session, required this.scene});

  final Session session;
  final Scene scene;

  @override
  State<TalkScreen> createState() => _TalkScreenState();
}

class _TalkScreenState extends State<TalkScreen> {
  final _typed = TextEditingController();
  final _typing = FocusNode(), _keys = FocusNode();

  String? _talk;
  _Now _now = _Now.starting;
  Line? _mara;
  String _before = '', _you = '';
  String? _problem, _note;
  Line? _help;
  bool _helped = false, _showTyping = false, _goalReached = false, _ended = false;
  late bool _meant = !_session.preferences.immersion;

  /// Watches for the end of what the learner says while the hands are free.
  StreamSubscription<double>? _ear;

  // The correction on screen, the turn it belongs to, and whether the next recording repeats it.
  ({Correction correction, String turn, int number})? _fix;
  bool _repeating = false;

  Session get _session => widget.session;
  bool get _canRecord => _now == _Now.ready || _now == _Now.mara;

  @override
  void initState() {
    super.initState();
    _begin();
  }

  @override
  void dispose() {
    unawaited(_ear?.cancel());
    unawaited(_session.sounds.stop());
    unawaited(_session.sounds.finish());
    // Leaving with the back button also ends the conversation, so it appears in the history.
    if (_talk != null && !_ended) unawaited(_quietly(_session.endTalk(_talk!)));
    _typed.dispose();
    _typing.dispose();
    _keys.dispose();
    super.dispose();
  }

  Future<void> _quietly(Future<void> work) async {
    try {
      await work;
    } on ApiException {
      // Nobody is waiting for this any more.
    }
  }

  void _show(VoidCallback change) {
    if (mounted) setState(change);
  }

  Future<void> _begin() async {
    _show(() {
      _now = _Now.starting;
      _problem = null;
    });
    try {
      final talk = await _session.startTalk(widget.scene.key);
      _talk = talk.id;
      if (!mounted) return await _quietly(_session.endTalk(talk.id));
      await _speak(talk.opening);
    } on ApiException catch (error) {
      _show(() => _problem = error.message);
    }
  }

  Future<void> _speak(Line line) async {
    _show(() {
      _before = _mara?.target ?? '';
      _mara = line;
      _now = _Now.mara;
    });
    await _hear();
  }

  Future<void> _hear({bool slow = false}) async {
    final line = _mara;
    if (line == null) return;
    _show(() => _now = _Now.mara);
    try {
      await _session.say(line.target, slow: slow);
    } on ApiException catch (error) {
      _show(() => _note = error.message);
    }
    // Something else may have started while she was speaking.
    if (_now != _Now.mara || !identical(line, _mara)) return;
    _show(() => _now = _Now.ready);
    if (mounted && _session.handsFree && _session.can.hears && !_showTyping) await _mic();
  }

  Future<void> _mic() async {
    if (_now == _Now.listening) return _done();
    if (!_canRecord) return;
    setState(() {
      _now = _Now.listening;
      _note = _problem = null;
      _you = '';
      _showTyping = false;
      // Without hands nobody could have closed it yet, so it stays to be read.
      if (!_repeating && !_session.handsFree) _fix = null;
    });
    bool started;
    try {
      started = await _session.sounds.record();
    } on Exception {
      started = false;
    }
    if (!started) {
      _show(() {
        _now = _Now.ready;
        _repeating = false;
        _note =
            'Aditok cannot use the microphone. Allow it in the settings of this device, or type.';
      });
    } else if (_session.handsFree) {
      _waitForSilence();
    }
  }

  /// Ends the recording when the learner has spoken and then been quiet for a while.
  void _waitForSilence() {
    const pause = Duration(milliseconds: 1800), patience = Duration(seconds: 15);
    final sinceStart = Stopwatch()..start(), sinceVoice = Stopwatch();
    var quietest = 0.0, voiced = 0;
    unawaited(_ear?.cancel());
    _ear = _session.sounds.loudness.listen((level) {
      if (_now != _Now.listening) return;
      quietest = math.min(quietest, math.max(level, -60));
      if (level > quietest + 12) {
        voiced++;
        sinceVoice
          ..reset()
          ..start();
      } else if (voiced >= 2 && sinceVoice.elapsed > pause) {
        unawaited(_ear?.cancel());
        unawaited(_done());
      } else if (voiced < 2 && sinceStart.elapsed > patience) {
        unawaited(_ear?.cancel());
        unawaited(_session.sounds.finish());
        _show(() {
          _now = _Now.ready;
          _repeating = false;
          _note = 'I stopped listening. Tap when you want to go on.';
        });
      }
    });
  }

  Future<void> _done() async {
    unawaited(_ear?.cancel());
    setState(() => _now = _Now.thinking);
    final spoken = await _session.sounds.finish();
    if (spoken == null || spoken.length < const Duration(milliseconds: 400)) {
      _show(() {
        _now = _Now.ready;
        _note = 'That was very short. Tap, speak, then tap again.';
      });
    } else if (_repeating) {
      await _repeat(spoken);
    } else {
      await _answer(spoken: spoken);
    }
  }

  Future<void> _repeat(Recording spoken) async {
    final fix = _fix!;
    _repeating = false;
    try {
      final result = await _session.sayAgain(fix.turn, fix.number, spoken);
      _show(() {
        _note = result.right
            ? 'Yes, that is it.'
            : 'I heard: ${result.heard.isEmpty ? 'nothing clear' : result.heard}';
        if (result.right) _fix = null;
      });
    } on ApiException catch (error) {
      _show(() => _note = error.message);
    }
    _show(() => _now = _Now.ready);
  }

  Future<void> _answer({String? text, Recording? spoken}) async {
    setState(() {
      _now = _Now.thinking;
      _problem = _note = null;
      _fix = null;
      _you = text ?? '';
    });
    try {
      final turn = await _session.answer(_talk!, text: text, spoken: spoken, helped: _helped);
      if (turn.unclear) {
        _show(() {
          _now = _Now.ready;
          _note = 'I did not hear any words. Try once more, a little closer to the microphone.';
        });
        return;
      }
      _typed.clear();
      _show(() {
        _you = turn.heard;
        _help = null;
        _helped = _showTyping = false;
        _goalReached = _goalReached || turn.goalReached;
      });
      unawaited(_check(turn.id));
      await _speak(turn.reply!);
    } on ApiException catch (error) {
      _show(() {
        _now = _Now.ready;
        _problem = error.message;
      });
    }
  }

  /// Corrections arrive while Mara is already answering, so nobody waits for them.
  Future<void> _check(String turn) async {
    final when = _session.preferences.corrections;
    List<Correction>? found;
    try {
      // Asked for in every mode, because the report shows them all.
      found = await _session.check(turn);
    } on ApiException {
      return;
    }
    if (found == null || when == Corrections.end) return;
    final shown = found.indexWhere((c) => when == Corrections.immediate || !(c.maybe || c.doubt));
    // A late correction must not cover the next answer.
    if (shown < 0 || _now == _Now.listening || _now == _Now.thinking) return;
    final correction = found[shown];
    _show(() => _fix = (correction: correction, turn: turn, number: shown));
  }

  Future<void> _dispute() async {
    final fix = _fix!;
    setState(() {
      _fix = null;
      _note = 'Thanks. This will not count as a mistake.';
    });
    await _quietly(_session.dispute(fix.turn));
  }

  Future<void> _hint() async {
    if (!_canRecord) return;
    // The first hint is only a start. Asking again gives a whole answer.
    final whole = _help != null;
    setState(() {
      _now = _Now.thinking;
      _note = _problem = null;
      _fix = null;
    });
    try {
      final help = await _session.help(_talk!, whole: whole);
      _show(() {
        _help = help;
        _helped = true;
        _you = '';
      });
    } on ApiException catch (error) {
      _show(() => _problem = error.message);
    }
    _show(() => _now = _Now.ready);
  }

  Future<void> _end() async {
    setState(() => _now = _Now.ending);
    await _session.sounds.stop();
    await _session.sounds.finish();
    try {
      final report = _talk == null ? null : await _session.endTalk(_talk!);
      _ended = true;
      if (!mounted) return;
      if (report == null) {
        Navigator.of(context).pop();
      } else {
        unawaited(
          Navigator.of(context).pushReplacement(
            MaterialPageRoute<void>(
              builder: (_) => ReportScreen(session: _session, report: report),
            ),
          ),
        );
      }
    } on ApiException catch (error) {
      _show(() {
        _now = _Now.ready;
        _problem = error.message;
      });
    }
  }

  /// On a computer, holding the space bar records.
  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.space || _typing.hasFocus) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent && _canRecord) _mic();
    if (event is KeyUpEvent && _now == _Now.listening) _done();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final wide = MediaQuery.sizeOf(context).width >= 800;
    final marasShare = switch (_now) {
      _Now.starting || _Now.mara => .56,
      _ => _fix != null || _help != null || _showTyping ? .35 : .38,
    };
    final still = MediaQuery.disableAnimationsOf(context);
    return Focus(
      focusNode: _keys,
      autofocus: true,
      onKeyEvent: _key,
      child: Scaffold(
        backgroundColor: Palette.ochre,
        body: TweenAnimationBuilder(
          tween: Tween(end: wide ? .4 : marasShare),
          duration: Duration(milliseconds: still ? 0 : 400),
          curve: Curves.easeInOut,
          builder: (context, share, child) => CustomPaint(
            painter: _Halves(share, p.cobalt, sideways: wide),
            child: _Split(share: share, sideways: wide, first: _marasHalf(wide), second: child!),
          ),
          child: _yourHalf(wide),
        ),
      ),
    );
  }

  Widget _marasHalf(bool wide) {
    final speaking = _now == _Now.starting || _now == _Now.mara;
    return DefaultTextStyle.merge(
      style: const TextStyle(color: Palette.cream),
      child: SafeArea(
        bottom: false,
        right: !wide,
        child: Padding(
          padding: EdgeInsets.fromLTRB(wide ? 36 : 20, wide ? 32 : 14, wide ? 24 : 20, 30),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Mara, AI tutor',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                    ),
                  ),
                  if (!wide) _endButton('End', onCobalt: true),
                ],
              ),
              // The small half on a phone has room for her sentence only.
              if (wide || speaking) ...[
                const SizedBox(height: 8),
                Text(_goalReached ? 'Goal reached' : widget.scene.goal),
              ],
              Expanded(
                child: Align(
                  alignment: Alignment.bottomLeft,
                  child: SingleChildScrollView(
                    reverse: true,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (_before.isNotEmpty && (wide || speaking))
                          Padding(
                            padding: const EdgeInsets.only(bottom: 14, top: 12),
                            child: Spoken(_before),
                          ),
                        Semantics(
                          liveRegion: true,
                          child: DisplayScale(
                            child: Readable(
                              _mara?.target ?? '…',
                              session: _session,
                              style: display(
                                wide
                                    ? 40
                                    : speaking
                                    ? 36
                                    : 25,
                                color: Palette.cream,
                              ),
                            ),
                          ),
                        ),
                        if (_mara != null && _meant)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Text(_mara!.meaning, style: const TextStyle(fontSize: 17)),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 18,
                children: [
                  _link('Again', Icons.volume_up_rounded, _canRecord ? _hear : null),
                  _link(
                    'Slowly',
                    Icons.slow_motion_video_rounded,
                    _canRecord ? () => _hear(slow: true) : null,
                  ),
                  if (_session.can.hears)
                    _link(
                      _session.handsFree ? 'Hands free: on' : 'Hands free: off',
                      Icons.front_hand_outlined,
                      () async {
                        await _session.setHandsFree(!_session.handsFree);
                        _show(() {});
                      },
                    ),
                  _link(
                    _meant ? 'Hide the meaning' : 'Show the meaning',
                    Icons.translate_rounded,
                    () => setState(() => _meant = !_meant),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _link(String label, IconData icon, VoidCallback? onTap, {Color color = Palette.cream}) =>
      Tappable(
        onTap: onTap,
        button: true,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 46),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 21, color: color),
              const SizedBox(width: 7),
              Text(
                label,
                style: TextStyle(fontWeight: FontWeight.w800, color: color),
              ),
            ],
          ),
        ),
      );

  Widget _endButton(String label, {required bool onCobalt}) {
    final color = onCobalt ? Palette.cream : Palette.onOchre;
    return Tappable(
      onTap: _now == _Now.ending ? null : _end,
      button: true,
      radius: 22,
      child: Container(
        constraints: const BoxConstraints(minHeight: 44),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
        decoration: BoxDecoration(
          border: Border.all(color: color, width: 2),
          borderRadius: BorderRadius.circular(22),
        ),
        child: Text(
          _now == _Now.ending ? 'One moment' : label,
          style: TextStyle(fontWeight: FontWeight.w800, color: color),
        ),
      ),
    );
  }

  Widget _yourHalf(bool wide) => DefaultTextStyle.merge(
    style: const TextStyle(color: Palette.onOchre),
    child: SafeArea(
      top: wide,
      child: Padding(
        padding: EdgeInsets.fromLTRB(wide ? 44 : 20, wide ? 32 : 30, wide ? 36 : 20, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (wide)
              Row(
                children: [
                  const Expanded(
                    child: Text('You', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                  ),
                  _endButton('End and see the report', onCobalt: false),
                ],
              ),
            Expanded(
              child: Align(
                alignment: wide ? Alignment.centerLeft : Alignment.topLeft,
                child: SingleChildScrollView(child: _middle(wide)),
              ),
            ),
            const SizedBox(height: 10),
            if (_showTyping) _typeRow() else _controls(wide),
          ],
        ),
      ),
    ),
  );

  String get _state => switch (_now) {
    _Now.starting => _problem == null ? 'Mara is getting ready' : '',
    _Now.mara => _session.can.speaks ? 'Mara is speaking' : '',
    _Now.listening =>
      _repeating
          ? 'Say the sentence again'
          : _session.handsFree
          ? 'Listening. I answer when you stop.'
          : 'Listening. Pause as long as you like.',
    _Now.thinking => 'One moment',
    _Now.ending => 'Writing your report',
    _Now.ready => '',
  };

  Widget _middle(bool wide) {
    final fix = _fix, help = _help;
    const strong = TextStyle(fontWeight: FontWeight.w700);
    return Semantics(
      liveRegion: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_problem != null) ...[
            Text(_problem!, style: strong),
            const SizedBox(height: 10),
            if (_talk == null) AditokButton('Try again', onPressed: _begin),
          ] else if (_note != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(_note!, style: strong),
            )
          else if (_state.isNotEmpty)
            Text(_state, style: strong),
          if (fix != null) ...[
            const SizedBox(height: 4),
            Text(
              fix.correction.maybe || fix.correction.doubt
                  ? 'Did you say this right?'
                  : 'One small thing',
              style: strong,
            ),
            const SizedBox(height: 8),
            _fixCard(fix.correction),
          ] else if (help != null && _now != _Now.listening) ...[
            const Text('Start like this, then finish it yourself', style: strong),
            const SizedBox(height: 6),
            DisplayScale(
              child: Spoken(help.target, style: display(wide ? 40 : 30, color: Palette.onOchre)),
            ),
            if (_meant) ...[const SizedBox(height: 6), Text(help.meaning)],
            const SizedBox(height: 6),
            const Text('Need more? Tap Hint again.'),
          ] else if (_you.isNotEmpty) ...[
            const SizedBox(height: 6),
            DisplayScale(
              child: Spoken(_you, style: display(wide ? 40 : 26, color: Palette.onOchre)),
            ),
          ],
        ],
      ),
    );
  }

  Widget _fixCard(Correction correction) {
    final p = Palette.of(context);
    Widget half(Widget button) => Expanded(child: button);
    return DefaultTextStyle.merge(
      style: TextStyle(color: p.ink),
      child: Panel(
        raised: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: CorrectionText(correction)),
                const SizedBox(width: 10),
                RoundButton(
                  Icons.volume_up_rounded,
                  label: 'Hear the sentence',
                  onTap: _canRecord ? () => _quietly(_session.say(correction.better)) : null,
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                half(
                  AditokButton(
                    'Say it again',
                    look: ButtonLook.speak,
                    onPressed: _canRecord
                        ? () {
                            _repeating = true;
                            _mic();
                          }
                        : null,
                  ),
                ),
                const SizedBox(width: 12),
                half(AditokButton('I said it right', onPressed: _dispute)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _controls(bool wide) {
    final listening = _now == _Now.listening;
    final caption = listening
        ? 'Tap when you are done'
        : wide
        ? 'Hold the space bar to talk'
        : 'Tap to answer';
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: _link(
                  'Hint',
                  Icons.lightbulb_outline_rounded,
                  _canRecord ? _hint : null,
                  color: Palette.onOchre,
                ),
              ),
            ),
            if (_session.can.hears) _micButton(caption, listening),
            Expanded(
              child: Align(
                alignment: Alignment.centerRight,
                child: _link(
                  'Type',
                  Icons.keyboard_alt_outlined,
                  _canRecord
                      ? () {
                          setState(() => _showTyping = true);
                          _typing.requestFocus();
                        }
                      : null,
                  color: Palette.onOchre,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (_session.can.hears)
          ExcludeSemantics(
            child: Text(caption, style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
      ],
    );
  }

  Widget _micButton(String label, bool listening) {
    final enabled = _canRecord || listening;
    return Tappable(
      onTap: enabled ? _mic : null,
      button: true,
      label: label,
      radius: 42,
      child: Container(
        width: 84,
        height: 84,
        decoration: BoxDecoration(
          color: enabled ? Palette.vermilion : Palette.ochre,
          shape: BoxShape.circle,
          border: Border.all(color: Palette.onOchre, width: 2),
          boxShadow: enabled
              ? const [BoxShadow(color: Palette.onOchre, offset: Offset(4, 4))]
              : null,
        ),
        child: Icon(
          listening ? Icons.stop_rounded : Icons.mic_none_rounded,
          size: 38,
          color: enabled ? Palette.cream : Palette.onOchre,
        ),
      ),
    );
  }

  Widget _typeRow() {
    final p = Palette.of(context);
    void send() {
      final text = _typed.text.trim();
      if (text.isNotEmpty && _canRecord) _answer(text: text);
    }

    return Column(
      children: [
        TextField(
          controller: _typed,
          focusNode: _typing,
          maxLength: 300,
          textInputAction: TextInputAction.send,
          style: TextStyle(color: p.ink),
          textDirection: Speaking.of(context).direction,
          decoration: field(
            p,
            'Write in ${Speaking.of(context).name}',
          ).copyWith(filled: true, fillColor: p.card),
          onSubmitted: (_) => send(),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: AditokButton(
                'Speak instead',
                onPressed: () => setState(() => _showTyping = false),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: AditokButton(
                'Send',
                look: ButtonLook.speak,
                onPressed: _canRecord ? send : null,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Puts the two halves above each other, or side by side on a wide window.
class _Split extends StatelessWidget {
  const _Split({
    required this.share,
    required this.sideways,
    required this.first,
    required this.second,
  });

  final double share;
  final bool sideways;
  final Widget first, second;

  @override
  Widget build(BuildContext context) => Flex(
    direction: sideways ? Axis.horizontal : Axis.vertical,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Expanded(flex: (share * 1000).round(), child: first),
      Expanded(flex: ((1 - share) * 1000).round(), child: second),
    ],
  );
}

/// Mara's half in cobalt over the learner's ochre, with a wave between them.
class _Halves extends CustomPainter {
  const _Halves(this.share, this.color, {required this.sideways});

  final double share;
  final Color color;
  final bool sideways;

  @override
  void paint(Canvas canvas, Size size) {
    final along = sideways ? size.height : size.width;
    final edge = (sideways ? size.width : size.height) * share;
    Offset at(double along, double across) =>
        sideways ? Offset(across, along) : Offset(along, across);
    final wave = <Offset>[
      for (var x = 0.0; x <= along + 4; x += 4)
        at(x, edge + math.sin(x / along * math.pi * (sideways ? 5 : 3) + share * 9) * 13),
    ];
    final end = at(along, 0);
    final path = Path()..addPolygon([Offset.zero, ...wave, end], true);
    canvas.drawPath(path, Paint()..color = color);
    canvas.drawPath(
      Path()..addPolygon(wave, false),
      Paint()
        ..color = Palette.onOchre
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3,
    );
  }

  @override
  bool shouldRepaint(_Halves old) => old.share != share || old.color != color;
}
