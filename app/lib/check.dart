import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'engine/engine.dart' show KeyRing;
import 'line.dart';
import 'server.dart';

typedef _Ask = Future<http.Response> Function(String method, String path, [Object? body]);

/// Keeps nothing on the computer, so that two learners do not share one sign-in.
class _Pocket implements KeyRing {
  final _keys = <String, String?>{};

  @override
  Future<String?> read(String service) async => _keys[service];

  @override
  Future<void> write(String service, String? key) async => _keys[service] = key;
}

Future<_Ask> _device(String home) async {
  final app = OnDevice(http.Client(), home: Directory(home), keys: _Pocket());
  await app.find();
  return (method, path, [body]) async {
    final request = http.Request(method, Uri.parse('http://aditok/v1$path'));
    if (body != null) request.body = jsonEncode(body);
    final reply = await http.Response.fromStream(await app.send(request));
    if (reply.statusCode >= 400) throw StateError('$method $path: ${reply.body}');
    return reply;
  };
}

dynamic _read(http.Response reply) => jsonDecode(utf8.decode(reply.bodyBytes));

/// Two learners who exist for a moment meet in the exchange, and one calls the other. This needs
/// the real meeting place and the real line, and no microphone.
Future<String> _tryCall(String folder) async {
  final people = <_Ask>[], lines = <CallLine>[];
  try {
    for (final (n, (learns, speaks)) in [('hi', 'sw'), ('sw', 'hi')].indexed) {
      final ask = await _device('$folder/caller$n');
      await ask('POST', '/guest', {'display_name': 'Check', 'age_confirmed': true});
      final List courses = _read(await ask('GET', '/courses'));
      final course = courses.firstWhere((c) => c['language_code'] == learns);
      await ask('POST', '/enrolments', {'course_id': course['id']});
      people.add(ask);
      await ask('PUT', '/exchange', {
        'name': 'Check $n',
        'speaks': [speaks],
        'goals': {learns: 'A1'},
        'learns': learns,
        'topics': <String>[],
        'adult': true,
      });
    }
    final [one, two] = people;
    final ids = [for (final ask in people) _read(await ask('GET', '/exchange'))['me']['id']];
    final made = _read(await one('POST', '/exchange/invites', {'make': true}));
    await two('POST', '/exchange/enter', {'code': made['invites'][0]['code']});
    if (_read(await one('GET', '/exchange/chats/${ids[1]}'))['calls'] != true) return 'off';
    for (final (n, ask) in people.indexed) {
      final way = '/exchange/chats/${ids[1 - n]}/call';
      final ring = _read(await ask('POST', way, {'video': false, 'answer': n == 1}));
      final line = LiveKitLine();
      lines.add(line);
      await line.connect(ring['url'], ring['ticket']);
    }
    for (var n = 0; n < 40; n++) {
      if (lines.every((line) => line.together)) return 'together';
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    return 'apart';
  } finally {
    for (final line in lines) {
      await line.hangUp();
    }
    // A problem here must not hide the one before it.
    for (final ask in people) {
      await ask(
        'DELETE',
        '/me',
      ).then<void>((_) {}, onError: (Object error) => stderr.writeln(error));
    }
  }
}

/// Tries a packaged desktop app without its window: every course opens at its highest level and
/// the voice speaks. Started with "aditok --check FOLDER". The report and sounds go to FOLDER.
Future<void> check(String folder) async {
  final report = <String, Object?>{};
  try {
    final ask = await _device('$folder/record');
    await ask('POST', '/guest', {'display_name': 'Check', 'age_confirmed': true});
    final opened = report['opened'] = <String>[];
    final courses = _read(await ask('GET', '/courses')) as List;
    for (final {'id': String id, 'language_code': String code, 'levels': List levels}
        in courses.cast<Map<String, dynamic>>()) {
      await ask('POST', '/enrolments', {'course_id': id, 'level': levels.last});
      final today = _read(await ask('GET', '/home'));
      await ask('GET', '/lessons/${today['next_lesson']['id']}');
      opened.add(code);
    }
    report['abilities'] = jsonDecode((await ask('GET', '/abilities')).body);
    final sounds = report['sounds'] = <String, int>{};
    for (final (code, text) in [
      ('de', 'Guten Morgen'),
      ('zh', '早上好'),
      ('sw', 'Habari za asubuhi'),
    ]) {
      final course = courses.firstWhere((c) => c['language_code'] == code);
      await ask('POST', '/enrolments', {'course_id': course['id']});
      final sound = await ask('GET', '/speech?text=${Uri.encodeQueryComponent(text)}');
      await File('$folder/$code.wav').writeAsBytes(sound.bodyBytes);
      sounds[code] = sound.bodyBytes.length;
    }
    if (Platform.environment['ADITOK_TRY_CALL'] == '1') {
      report['call'] = await _tryCall(folder);
    }
  } catch (error) {
    report['error'] = '$error'; // The report is the only way to see it.
  }
  await File('$folder/report.json').writeAsString(jsonEncode(report));
  exit(report.containsKey('error') ? 1 : 0);
}
