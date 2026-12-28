import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'api.dart';
import 'engine/course.dart';
import 'engine/engine.dart';
import 'engine/store.dart';
import 'engine/voice.dart';
import 'session.dart';

/// Where the app finds what answers its requests.
abstract interface class Server {
  /// Whether it runs on this device, for this learner alone. Then it needs the learner's own keys.
  bool get isOwn;

  Future<Uri> find();
}

/// An address known when the app was built.
class FixedServer implements Server {
  const FixedServer(this.address);

  final Uri address;

  @override
  bool get isOwn => false;

  @override
  Future<Uri> find() async => address;
}

class SecureKeys implements KeyRing {
  static const _storage = FlutterSecureStorage();

  @override
  Future<String?> read(String service) => _storage.read(key: 'key_$service');

  @override
  Future<void> write(String service, String? key) =>
      _storage.write(key: 'key_$service', value: key);
}

/// Everything inside the app itself: lessons, the learner's record and Mara's voice.
///
/// It stands where the connection to a server would be, and nobody has to sign in to it.
class OnDevice extends http.BaseClient implements Server, TokenStore {
  OnDevice(this._internet);

  static const _files = MethodChannel('aditok/files');

  final http.Client _internet;
  Engine? _engine;

  @override
  bool get isOwn => true;

  @override
  Future<Uri> find() async {
    try {
      _engine ??= await _open();
    } on Exception catch (error) {
      debugPrint('$error');
      throw const ApiException(
        'not_opened',
        'Aditok could not open your lessons. Check that this device has free space, then try again.',
      );
    }
    return Uri.parse('http://aditok');
  }

  Future<Engine> _open() async {
    final folder = await getApplicationSupportDirectory();
    final models = await _models();
    final engine = Engine(
      store: Store('${folder.path}/aditok.db'),
      shelf: CourseInfo.read(await rootBundle.loadString('assets/course/courses.json')),
      read: (file) => rootBundle.loadString('assets/course/$file', cache: false),
      http: _internet,
      keys: SecureKeys(),
      voice: _voice(DeviceVoice.from(models)),
      ears: DeviceEars.from(models),
    );
    await engine.open();
    return engine;
  }

  static Voice? _voice(DeviceVoice? own) =>
      own != null && Platform.isAndroid ? QuickVoice(own, own.pace, _systemVoice) : own;

  static Future<Uint8List?> _systemVoice(String text, String language, {required bool slow}) async {
    try {
      return await _files.invokeMethod<Uint8List>('say', {
        'text': text,
        'language': language,
        'slow': slow,
      });
    } on PlatformException catch (error) {
      debugPrint('$error');
      return null;
    }
  }

  /// Where the voice is after unpacking it, which happens once. Null in a build without it.
  Future<String?> _models() async {
    try {
      return await _files.invokeMethod<String>('voice');
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      debugPrint('$error'); // Lessons work without it.
      return null;
    }
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => _engine!.send(request);

  /// Having a record here is what being signed in means.
  @override
  Future<String?> saved() async => _engine!.hasLearner ? 'on-this-device' : null;

  @override
  Future<void> save(String? token) async {}
}

Future<bool> _answers(http.Client client, Uri address) async {
  try {
    final reply = await client
        .get(address.resolve('/v1/health'))
        .timeout(const Duration(seconds: 5));
    return reply.statusCode == 200 && reply.body.contains('"ok"');
  } on Exception {
    return false;
  }
}

/// The backend that comes with the desktop app. It stops by itself when the app closes.
class BundledServer implements Server {
  BundledServer(this._client);

  static final _here = File(Platform.resolvedExecutable).parent.path;
  static final _program = File('$_here/server/aditok-server${Platform.isWindows ? '.exe' : ''}');

  static const _port = 8317;

  static bool get exists => _program.existsSync();

  final http.Client _client;
  // Kept for as long as the app runs, because letting go would close its input and stop it.
  // ignore: unused_field
  Process? _process;

  @override
  bool get isOwn => true;

  @override
  Future<Uri> find() async {
    final address = Uri.parse('http://127.0.0.1:$_port');
    if (await _answers(_client, address)) return address;
    final home = Platform.environment[Platform.isWindows ? 'LOCALAPPDATA' : 'HOME']!;
    final data = '$home/Aditok';
    var stopped = false;
    try {
      final process = _process = await Process.start(_program.path, [
        '$_here/server/postgres',
        data,
      ]);
      unawaited(process.stdout.drain<void>());
      unawaited(process.stderr.drain<void>());
      unawaited(process.exitCode.then((_) => stopped = true));
    } on ProcessException catch (error) {
      debugPrint('$error');
      stopped = true;
    }
    final patience = Stopwatch()..start();
    while (!stopped && patience.elapsed < const Duration(minutes: 2)) {
      if (await _answers(_client, address)) return address;
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    throw ApiException(
      'server_not_started',
      'Aditok could not start its lessons on this computer. Close it and open it again. If that '
          'does not help, the file server-problem.txt in $data says why.',
    );
  }
}
