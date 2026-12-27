import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';

/// Where the sign-in token is kept: Keychain, Keystore or the desktop's credential store.
abstract interface class TokenStore {
  Future<String?> read();
  Future<void> write(String? token);
}

class SecureTokenStore implements TokenStore {
  static const _storage = FlutterSecureStorage();
  static const _key = 'aditok_token';

  @override
  Future<String?> read() => _storage.read(key: _key);

  @override
  Future<void> write(String? token) => _storage.write(key: _key, value: token);
}

enum Stage { starting, startFailed, signedOut, ready }

/// Who is signed in, their course, and the settings kept on this device.
class Session extends ChangeNotifier {
  Session({required this.api, required this.tokens, required this.settings});

  final Api api;
  final TokenStore tokens;
  final SharedPreferencesAsync settings;

  Stage stage = Stage.starting;
  String problem = '';
  String name = '';
  String? _courseId;
  bool? dark;

  String get courseId => _courseId!;

  Future<void> start() async {
    stage = Stage.starting;
    notifyListeners();
    try {
      dark ??= await settings.getBool('dark');
      api.token = await tokens.read();
      if (api.token == null) {
        stage = Stage.signedOut;
      } else {
        await _load();
      }
    } on ApiException catch (error) {
      if (error.signedOut) {
        await _forget();
      } else {
        stage = Stage.startFailed;
        problem = error.message;
      }
    }
    notifyListeners();
  }

  Future<void> _load() async {
    name = (await api.call('GET', '/me'))['display_name'];
    _courseId = (await api.call('GET', '/courses'))[0]['id'];
    stage = Stage.ready;
  }

  Future<void> join({required String name, required String goal, required int minutes}) async {
    // A second try after a failure continues with the account the first one made.
    if (api.token == null) {
      final guest = await api.call('POST', '/guest', {'display_name': name, 'age_confirmed': true});
      api.token = guest['token'];
      await tokens.write(api.token);
    }
    final courses = await api.call('GET', '/courses');
    await api.call('POST', '/enrolments', {
      'course_id': courses[0]['id'],
      'goal': goal,
      'daily_minutes': minutes,
    });
    await _load();
    notifyListeners();
  }

  Future<void> setDark(bool value) async {
    dark = value;
    notifyListeners();
    await settings.setBool('dark', value);
  }

  Future<dynamic> export() => api.call('GET', '/me/export');

  Future<void> deleteAccount() async {
    await api.call('DELETE', '/me');
    await _forget();
    notifyListeners();
  }

  Future<void> _forget() async {
    await tokens.write(null);
    api.token = null;
    stage = Stage.signedOut;
  }

  Future<HomeData> home() async => HomeData(await api.call('GET', '/home?course_id=$courseId'));

  Future<List<Unit>> course() async => [
    for (final unit in (await api.call('GET', '/courses/$courseId'))['units']) Unit(unit),
  ];

  Future<Lesson> lesson(String id) async => Lesson(await api.call('GET', '/lessons/$id'));

  Future<Marked> submit({
    required String attemptId,
    required Exercise exercise,
    required List<String> answer,
    required bool helped,
    required Duration took,
    required DateTime at,
  }) async {
    final reply = await api.call('POST', '/attempts', {
      'attempts': [
        {
          'id': attemptId,
          'activity_version_id': exercise.versionId,
          'answer': answer,
          'help_used': helped,
          'duration_ms': took.inMilliseconds,
          'device_time': at.toUtc().toIso8601String(),
        },
      ],
    });
    return Marked(reply['results'][0]);
  }
}
