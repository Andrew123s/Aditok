import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';

/// Where the app finds its backend.
abstract interface class Server {
  /// Null when the learner has to say where it is.
  Future<Uri?> find();
}

/// An address known when the app was built.
class FixedServer implements Server {
  const FixedServer(this.address);

  final Uri address;

  @override
  Future<Uri?> find() async => address;
}

/// The backend on the learner's own computer, reached over the home network.
class HomeServer implements Server {
  HomeServer(this._settings, this._client);

  static const port = 8317;
  static const _key = 'server';

  final SharedPreferencesAsync _settings;
  final http.Client _client;

  @override
  Future<Uri?> find() async {
    final saved = await _settings.getString(_key);
    return saved == null ? null : Uri.parse(saved);
  }

  /// Accepts what the computer shows, such as 192.168.0.10:8317, with or without the port.
  static Uri? read(String typed) {
    final text = typed.trim().replaceFirst(RegExp('^https?://'), '');
    final uri = Uri.tryParse('http://$text');
    if (uri == null || !RegExp(r'^[\w.-]+$').hasMatch(uri.host)) return null;
    return Uri(scheme: 'http', host: uri.host, port: uri.hasPort ? uri.port : port);
  }

  Future<void> use(String typed) async {
    final address = read(typed);
    if (address == null || !await answers(_client, address)) {
      throw const ApiException(
        'no_server',
        'No answer from that address. Check that Aditok is open on your computer, that both are '
            'on the same Wi-Fi, and that Windows allowed Aditok on private networks.',
      );
    }
    await _settings.setString(_key, '$address');
  }
}

Future<bool> answers(http.Client client, Uri address) async {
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

  static bool get exists => _program.existsSync();

  final http.Client _client;
  // Kept for as long as the app runs, because letting go would close its input and stop it.
  // ignore: unused_field
  Process? _process;

  @override
  Future<Uri?> find() async {
    final address = Uri.parse('http://127.0.0.1:${HomeServer.port}');
    if (await answers(_client, address)) return address;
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
      if (await answers(_client, address)) return address;
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    throw ApiException(
      'server_not_started',
      'Aditok could not start its lessons on this computer. Close it and open it again. If that '
          'does not help, the file server-problem.txt in $data says why.',
    );
  }
}
