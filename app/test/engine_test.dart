import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:aditok/engine/course.dart';
import 'package:aditok/engine/engine.dart';
import 'package:aditok/engine/spacing.dart';
import 'package:aditok/engine/store.dart';
import 'package:aditok/engine/voice.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class MemoryKeys implements KeyRing {
  MemoryKeys([Map<String, String>? keys]) : keys = {...?keys};

  final Map<String, String> keys;

  @override
  Future<String?> read(String service) async => keys[service];

  @override
  Future<void> write(String service, String? key) async =>
      key == null ? keys.remove(service) : keys[service] = key;
}

class ScriptedEars implements Ears {
  @override
  bool get ready => true;

  String? next;

  @override
  void warm() {}

  @override
  Future<String?> hear(Uint8List wav) async => next;
}

/// The German A1 course that the server teaches, which the recording was made with.
Course readCourse() => Course.read(File('test/de-a1.json').readAsStringSync());
final germanA1 = CourseInfo({
  'id': readCourse().id,
  'language_code': 'de',
  'name': 'German',
  'own_name': 'Deutsch',
  'taught_in': 'en',
  'taught_in_name': 'English',
  'levels': ['A1'],
  'file': 'de-a1.json',
});
Future<String> readCourseFile(String file) async =>
    File(file == 'de-a1.json' ? 'test/$file' : 'assets/course/$file').readAsStringSync();

/// The AI services of the recording. Each reply is given once, and only to the same request.
class RecordedModels {
  RecordedModels(this.left);

  final List<dynamic> left;

  Future<http.Response> answer(http.Request request) async {
    final Object asked = request.url.path.endsWith('/transcriptions')
        ? RegExp(r'name="model"\r\n\r\n([\w.-]+)').firstMatch(request.body)![1]!
        : jsonDecode(request.body);
    final at = left.indexWhere((x) => _tidy(x['asked']) == _tidy(asked));
    if (at < 0) fail('The server did not ask this:\n${request.body}');
    final given = left.removeAt(at);
    return http.Response.bytes(
      utf8.encode(jsonEncode(given['reply'])),
      given['status'],
      headers: (given['headers'] as Map).cast(),
    );
  }

  /// The order of fields and the spaces inside a quoted JSON text do not matter.
  static String _tidy(Object? x) => switch (x) {
    Map() => '{${[for (final k in x.keys.toList()..sort()) '$k:${_tidy(x[k])}'].join(',')}}',
    List() => '[${x.map(_tidy).join(',')}]',
    _ => '$x'.replaceAll(RegExp(r'\s'), ''),
  };
}

final _id = RegExp(r'^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$');
final _time = RegExp(r'^\d{4}-\d\d-\d\dT\d\d:');

void main() {
  // The clock of the recording is UTC, and so must be the days of this test.
  test('the app answers like the server for a whole month', () async {
    final recorded = jsonDecode(File('test/recorded.json').readAsStringSync());
    final models = RecordedModels(recorded['ai']);
    final ears = ScriptedEars();
    var now = DateTime.now();
    final engine = Engine(
      store: Store('', clock: () => now),
      shelf: [germanA1],
      read: readCourseFile,
      http: MockClient(models.answer),
      keys: MemoryKeys({'groq': 'test'}),
      ears: ears,
      spacing: Spacing.exact(),
    );
    await engine.open();
    final ids = <String, String>{}; // made by the server: made here
    String here(String text) =>
        ids.entries.fold(text, (text, e) => text.replaceAll(e.key, e.value));

    void compare(Object? theirs, Object? ours, String where) {
      switch (theirs) {
        case Map():
          // The app knows more, such as levels, which the server does not have.
          expect((ours as Map).keys, containsAll(theirs.keys), reason: where);
          theirs.forEach((k, v) => compare(v, ours[k], '$where.$k'));
        case List():
          expect((ours as List).length, theirs.length, reason: '$where: $theirs\n$ours');
          for (final (i, x) in theirs.indexed) {
            compare(x, ours[i], '$where[$i]');
          }
        case String() when _id.hasMatch(theirs):
          expect(ours, matches(_id), reason: where);
          expect(ids.putIfAbsent(theirs, () => ours as String), ours, reason: where);
        case String() when _time.hasMatch(theirs):
          final apart = DateTime.parse(theirs).difference(DateTime.parse(ours as String));
          expect(apart.inMilliseconds.abs(), lessThan(3000), reason: '$where: $theirs, $ours');
        case double():
          expect(ours, closeTo(theirs, 1e-6), reason: where);
        case int() when where.contains('returns_in_minutes'):
          expect(ours, closeTo(theirs, 1), reason: where);
        case int() when where.endsWith('seconds'):
          expect(ours, closeTo(theirs, 1), reason: where);
        default:
          expect(ours, theirs, reason: where);
      }
    }

    for (final (n, step) in (recorded['steps'] as List).indexed) {
      now = DateTime.parse(step['at']);
      ears.next = step['hears'];
      final address = Uri.parse('http://app/v1${here(step['path'])}');
      final http.BaseRequest request;
      if (step['fields'] != null || step['file'] != null) {
        request = http.MultipartRequest(step['method'], address)
          ..fields.addAll({...?(step['fields'] as Map?)?.cast()})
          ..files.addAll([
            if (step['file'] != null) http.MultipartFile.fromBytes(step['file'], Uint8List(16)),
          ]);
      } else {
        request = http.Request(step['method'], address)
          ..body = step['body'] == null ? '' : here(jsonEncode(step['body']));
      }
      final reply = await http.Response.fromStream(await engine.send(request));
      final where = 'step $n, ${step['method']} ${step['path']}';
      final ours = reply.bodyBytes.isEmpty ? null : jsonDecode(utf8.decode(reply.bodyBytes));
      final int status = step['status'];
      expect(reply.statusCode >= 400, status >= 400, reason: '$where: ${step['reply']} $ours');
      if (step['path'] == '/guest') continue; // the token differs, as it should
      // Listening again goes on behind the screens. It must be over before the clock moves.
      await Future<void>.delayed(Duration.zero);
      compare(step['reply'], ours, where);
    }
    expect(models.left, isEmpty, reason: 'the server asked this too');
    expect(DateTime.now().timeZoneOffset, Duration.zero, reason: 'run this with TZ=UTC');
  });
}
