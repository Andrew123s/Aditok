import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'api.dart';
import 'engine/course.dart';
import 'engine/engine.dart';
import 'engine/packs.dart';
import 'engine/store.dart';
import 'engine/sync.dart';
import 'engine/voice.dart';
import 'session.dart';

/// Where the app finds what answers its requests.
abstract interface class Server {
  /// Whether it runs on this device, for this learner alone. Then it needs the learner's own keys.
  bool get isOwn;

  /// The speech models that this device downloads. Null where they came with the app.
  Packs? get packs;

  /// Speaks up when something from another device of this learner has arrived.
  Listenable? get news;

  Future<Uri> find();
}

/// An address known when the app was built.
class FixedServer implements Server {
  const FixedServer(this.address);

  final Uri address;

  @override
  bool get isOwn => false;

  @override
  Packs? get packs => null;

  @override
  Listenable? get news => null;

  @override
  Future<Uri> find() async => address;
}

class SecureKeys implements KeyRing {
  const SecureKeys();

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
  OnDevice(this._internet, {this._home, this._keys = const SecureKeys()});

  static const _files = MethodChannel('aditok/files');

  final http.Client _internet;

  /// Where the record is kept. Null for the usual place of this device.
  final Directory? _home;
  final KeyRing _keys;
  Engine? _engine;

  @override
  bool get isOwn => true;

  @override
  Packs? packs;

  @override
  Listenable? get news => _engine?.sync;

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
    final folder = _home ?? await getApplicationSupportDirectory();
    await folder.create(recursive: true);
    final shelf = CourseInfo.read(await rootBundle.loadString('assets/course/courses.json'));
    final (voice, ears) = await _speech({for (final course in shelf) course.languageCode});
    final engine = Engine(
      store: Store('${folder.path}/aditok.db'),
      shelf: shelf,
      read: (file) => rootBundle.loadString('assets/course/$file', cache: false),
      http: _internet,
      keys: _keys,
      voice: voice,
      ears: ears,
      meeting: Meeting.built,
    );
    await engine.open();
    return engine;
  }

  /// On a computer the models are beside the program. A phone downloads them, and speaks with the
  /// voice it came with until then.
  Future<(Voice?, Ears?)> _speech(Set<String> languages) async {
    if (!Platform.isAndroid && !Platform.isIOS) {
      final folder = '${File(Platform.resolvedExecutable).parent.path}/voice';
      return (DeviceVoice.from(folder), DeviceEars.from(folder));
    }
    final folder =
        await _ask<String>('folder') ?? '${(await getApplicationSupportDirectory()).path}/voice';
    final own = DeviceVoice(folder), ears = DeviceEars(folder);
    packs = Packs(
      folder,
      _internet,
      changed: () {
        own.look();
        ears.look();
      },
    );
    final installed = await _ask<List<Object?>>('voices', {
      'languages': [...languages],
    }).timeout(const Duration(seconds: 3), onTimeout: () => null);
    return (QuickVoice(own, own.pace, _systemVoice, {...?installed?.cast<String>()}), ears);
  }

  static Future<Uint8List?> _systemVoice(String text, String language, {required bool slow}) =>
      _ask('say', {'text': text, 'language': language, 'slow': slow});

  /// Null when this phone cannot do it.
  static Future<T?> _ask<T>(String what, [Object? how]) async {
    try {
      return await _files.invokeMethod<T>(what, how);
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
