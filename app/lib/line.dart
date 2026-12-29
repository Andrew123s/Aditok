import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' hide ConnectionState;
import 'package:livekit_client/livekit_client.dart';

/// The call could not begin, or a device in it could not be used.
class LineProblem implements Exception {
  const LineProblem(this.message);

  final String message;
}

/// One call between two people. It tells its listeners whenever something changes.
abstract class CallLine extends ChangeNotifier {
  /// The other one is in the call.
  bool get together;

  /// The connection is lost for good.
  bool get lost;

  /// It is trying to find the connection again.
  bool get searching;
  bool get microphone;
  bool get camera;

  /// Enters the call, with nothing switched on yet.
  Future<void> connect(String url, String ticket);
  Future<void> setMicrophone(bool on);
  Future<void> setCamera(bool on);

  /// Front or back.
  Future<void> turnCamera();
  Future<void> hangUp();

  /// What the cameras show. Null while a camera is off.
  Widget? get partnerPicture;
  Widget? get myPicture;
}

/// A call through LiveKit.
class LiveKitLine extends CallLine {
  static const _phone = MethodChannel('aditok/files');

  final _room = Room(
    roomOptions: const RoomOptions(
      adaptiveStream: true,
      dynacast: true,
      defaultCameraCaptureOptions: CameraCaptureOptions(params: VideoParametersPresets.h540_169),
      // People hold the phone in front of them, also without video.
      defaultAudioOutputOptions: AudioOutputOptions(speakerOn: true),
    ),
  );
  late final _listener = _room.createListener();
  bool _lost = false, _left = false, _front = true;

  /// A microphone or camera that is being switched, so that none stays on after the call.
  Future<void>? _switching;

  @override
  bool get lost => _lost;
  @override
  bool get searching => _room.connectionState == ConnectionState.reconnecting;
  @override
  bool get together => _room.remoteParticipants.isNotEmpty;
  @override
  bool get microphone => _room.localParticipant?.isMicrophoneEnabled() ?? false;
  @override
  bool get camera => _room.localParticipant?.isCameraEnabled() ?? false;

  @override
  Future<void> connect(String url, String ticket) async {
    _listener
      ..on<RoomDisconnectedEvent>((_) => _lost = true)
      ..listen((_) {
        if (!_left) notifyListeners();
      });
    try {
      await _room.connect(url, ticket).timeout(const Duration(seconds: 25));
    } catch (error) {
      debugPrint('$error');
      throw const LineProblem('The call could not begin. Check your connection and try again.');
    }
    // Somebody may have hung up in the meantime.
    if (_left) return _room.disconnect();
    await _stayAwake(true);
  }

  @override
  Future<void> setMicrophone(bool on) => _switch(
    () => _room.localParticipant?.setMicrophoneEnabled(on),
    'Aditok cannot use the microphone. Allow it in the settings of this device.',
  );

  @override
  Future<void> setCamera(bool on) => _switch(
    () => _room.localParticipant?.setCameraEnabled(on),
    'Aditok cannot use the camera. Allow it in the settings of this device, and close other '
    'programs that use it.',
  );

  // The packages below throw many kinds of things when a device is missing or not allowed.
  Future<void> _switch(Future<void>? Function() work, String problem) async {
    if (_left) return;
    try {
      await (_switching = work());
    } catch (error) {
      debugPrint('$error');
      throw LineProblem(problem);
    } finally {
      if (!_left) notifyListeners();
    }
  }

  @override
  Future<void> turnCamera() async {
    final track = _room.localParticipant?.videoTrackPublications.firstOrNull?.track;
    if (track == null) return;
    await _switch(() async {
      await track.setCameraPosition(_front ? CameraPosition.back : CameraPosition.front);
      _front = !_front;
    }, 'This device has no other camera.');
  }

  @override
  Future<void> hangUp() async {
    if (_left) return;
    _left = true;
    await _stayAwake(false);
    try {
      await _switching?.timeout(const Duration(seconds: 3));
    } catch (_) {
      // Whoever switched it has heard about it already.
    }
    try {
      await _room.disconnect();
      await _listener.dispose();
      await _room.dispose();
    } catch (error) {
      debugPrint('$error'); // The call is over in any case.
    }
  }

  /// The screen of a phone would go dark while two people talk.
  Future<void> _stayAwake(bool on) async {
    if (Platform.isAndroid) await _phone.invokeMethod<void>('awake', {'on': on});
  }

  Widget? _picture(TrackPublication? shown, {bool mirror = false}) {
    final track = shown?.track;
    if (shown == null || shown.muted || track is! VideoTrack) return null;
    return VideoTrackRenderer(
      track,
      key: ValueKey(track.sid),
      fit: VideoViewFit.contain,
      mirrorMode: mirror ? VideoViewMirrorMode.mirror : VideoViewMirrorMode.off,
    );
  }

  @override
  Widget? get partnerPicture =>
      _picture(_room.remoteParticipants.values.firstOrNull?.videoTrackPublications.firstOrNull);
  @override
  Widget? get myPicture =>
      _picture(_room.localParticipant?.videoTrackPublications.firstOrNull, mirror: _front);
}
