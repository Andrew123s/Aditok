import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'server.dart';

/// Tries a packaged desktop app without its window: every course opens at its highest level and
/// the voice speaks. Started with "aditok --check FOLDER". The report and sounds go to FOLDER.
Future<void> check(String folder) async {
  final report = <String, Object?>{};
  try {
    final app = OnDevice(http.Client(), home: Directory('$folder/record'));
    await app.find();
    Future<http.Response> ask(String method, String path, [Object? body]) async {
      final request = http.Request(method, Uri.parse('http://aditok/v1$path'));
      if (body != null) request.body = jsonEncode(body);
      final reply = await http.Response.fromStream(await app.send(request));
      if (reply.statusCode != 200) throw StateError('$method $path: ${reply.body}');
      return reply;
    }

    await ask('POST', '/guest', {'display_name': 'Check', 'age_confirmed': true});
    final opened = report['opened'] = <String>[];
    final courses = jsonDecode(utf8.decode((await ask('GET', '/courses')).bodyBytes)) as List;
    for (final {'id': String id, 'language_code': String code, 'levels': List levels}
        in courses.cast<Map<String, dynamic>>()) {
      await ask('POST', '/enrolments', {'course_id': id, 'level': levels.last});
      final today = jsonDecode(utf8.decode((await ask('GET', '/today')).bodyBytes));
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
  } catch (error) {
    report['error'] = '$error'; // The report is the only way to see it.
  }
  await File('$folder/report.json').writeAsString(jsonEncode(report));
  exit(report.containsKey('error') ? 1 : 0);
}
