import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:record/record.dart';

class Recording {
  const Recording(this.wav, this.length);

  final Uint8List wav;
  final Duration length;
}

/// The loudspeaker and the microphone.
abstract interface class Sounds {
  /// Plays sounds one after another, and makes each while the one before it plays. Finishes when
  /// the last has ended or something stopped them.
  Future<void> play(List<Future<Uint8List> Function()> sounds);

  Future<void> stop();

  /// False if the learner has not allowed the microphone.
  Future<bool> record();

  /// How loud the microphone hears it now, in decibels below the loudest possible.
  Stream<double> get loudness;

  /// Null if nothing was being recorded.
  Future<Recording?> finish();
}

class DeviceSounds implements Sounds {
  AudioPlayer? _player;
  final _recorder = AudioRecorder();
  final _clock = Stopwatch();
  Completer<void>? _playing;
  String? _file;

  // Grows with every start and stop, so that a sound made too late is not played any more.
  int _turn = 0;

  @override
  Future<void> play(List<Future<Uint8List> Function()> sounds) async {
    await stop();
    final turn = _turn;
    Future<Uint8List> make(int n) => sounds[n]()..ignore();
    Future<Uint8List>? next = sounds.isEmpty ? null : make(0);
    for (var n = 0; n < sounds.length; n++) {
      final wav = await next!;
      if (turn != _turn) return;
      if (n + 1 < sounds.length) next = make(n + 1);
      await _playOne(wav);
      if (turn != _turn) return;
    }
  }

  Future<void> _playOne(Uint8List wav) async {
    final player = _player ??= AudioPlayer()..onPlayerComplete.listen((_) => _ended());
    final done = _playing = Completer<void>();
    await player.play(BytesSource(wav, mimeType: 'audio/wav'));
    // A device that never reports the end must not leave the app waiting.
    final seconds = (wav.length - 44) / _bytesPerSecond(wav);
    await done.future.timeout(
      Duration(milliseconds: (seconds * 1000).round() + 1500),
      onTimeout: () {},
    );
  }

  int _bytesPerSecond(Uint8List wav) =>
      ByteData.sublistView(wav).getUint32(28, Endian.little).clamp(8000, 1 << 24);

  void _ended() {
    if (_playing?.isCompleted == false) _playing!.complete();
  }

  @override
  Future<void> stop() async {
    _turn++;
    _ended();
    await _player?.stop();
  }

  @override
  Future<bool> record() async {
    await stop();
    if (!await _recorder.hasPermission()) return false;
    final file = '${Directory.systemTemp.path}${Platform.pathSeparator}aditok-turn.wav';
    await _recorder.start(
      const RecordConfig(encoder: AudioEncoder.wav, sampleRate: 16000, numChannels: 1),
      path: file,
    );
    _file = file;
    _clock
      ..reset()
      ..start();
    return true;
  }

  @override
  Stream<double> get loudness =>
      _recorder.onAmplitudeChanged(const Duration(milliseconds: 150)).map((a) => a.current);

  @override
  Future<Recording?> finish() async {
    if (_file == null) return null;
    final length = _clock.elapsed;
    final file = File(await _recorder.stop() ?? _file!);
    _file = null;
    if (!await file.exists()) return null;
    final wav = await file.readAsBytes();
    // Recordings are never kept on the device.
    await file.delete();
    return Recording(wav, length);
  }
}
