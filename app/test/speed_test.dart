import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:aditok/engine/course.dart';
import 'package:aditok/engine/engine.dart';
import 'package:aditok/engine/gateway.dart';
import 'package:aditok/engine/spacing.dart';
import 'package:aditok/engine/store.dart';
import 'package:aditok/engine/voice.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'engine_test.dart' show MemoryKeys, germanA1, readCourse, readCourseFile;

const _schema = {
  'type': 'object',
  'properties': {
    'ok': {'type': 'boolean'},
  },
};

http.Response _says(Object data) => http.Response(
  jsonEncode({
    'choices': [
      {
        'message': {'content': jsonEncode(data)},
      },
    ],
  }),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

class _SlowEars implements Ears {
  @override
  bool get ready => true;

  final heard = Completer<String?>();

  @override
  void warm() {}

  @override
  Future<String?> hear(Uint8List wav) => heard.future;
}

class _Voice implements Voice {
  int said = 0;

  @override
  bool speaks(String language) => true;

  @override
  Future<Uint8List> say(String text, String language, {bool slow = false, int speaker = 1}) async {
    said++;
    return Uint8List(1);
  }
}

void main() {
  String model(http.Request request) => jsonDecode(request.body)['model'];

  test('a slow model gets company, and the first good answer counts', () async {
    final asked = <String>[];
    final gateway = Gateway(
      MockClient((request) async {
        asked.add(model(request));
        if (asked.length == 1) await Future<void>.delayed(const Duration(milliseconds: 600));
        return _says({'ok': true});
      }),
    )..use(usual(google: 'test'));
    final reply = await gateway.chat(
      'talk',
      [],
      schema: _schema,
      most: 10,
      hurry: const Duration(milliseconds: 50),
    );
    expect(asked, ['gemini-3.5-flash-lite', 'gemini-helium']);
    expect(reply.provider, 'google-helium');
  });

  test('an overloaded model is replaced at once', () async {
    final gateway = Gateway(
      MockClient(
        (request) async => model(request) == 'gemini-helium'
            ? _says({'ok': true})
            : http.Response('overloaded', 503),
      ),
    )..use(usual(google: 'test'));
    final clock = Stopwatch()..start();
    final reply = await gateway.chat(
      'talk',
      [],
      schema: _schema,
      most: 10,
      hurry: const Duration(seconds: 5),
    );
    expect(reply.provider, 'google-helium');
    expect(clock.elapsed, lessThan(const Duration(seconds: 1)));
  });

  test('slow ears do not hold up the answer, and still help to check it', () async {
    final ears = _SlowEars();
    final engine = Engine(
      store: Store(''),
      shelf: [germanA1],
      read: readCourseFile,
      http: MockClient((request) async {
        if (request.url.path.endsWith('/transcriptions')) {
          return http.Response(
            '{"segments":[{"text":"Ich habe einen Bruder."}]}',
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return _says({'target': 'Schön!', 'meaning': 'Nice!', 'goal_reached': false});
      }),
      keys: MemoryKeys({'groq': 'test'}),
      ears: ears,
      spacing: Spacing.exact(),
    );
    await engine.open();
    Future<dynamic> ask(http.BaseRequest request) async => jsonDecode(
      utf8.decode((await http.Response.fromStream(await engine.send(request))).bodyBytes),
    );
    Uri at(String path) => Uri.parse('http://app/v1$path');
    http.Request post(String path, Object body) =>
        http.Request('POST', at(path))..body = jsonEncode(body);
    await ask(post('/guest', {'display_name': 'Ada', 'age_confirmed': true}));
    final course = (await ask(http.Request('GET', at('/courses'))))[0]['id'];
    await ask(post('/enrolments', {'course_id': course, 'goal': 'Travel', 'daily_minutes': 20}));
    final talk = await ask(
      post('/conversations', {'course_id': course, 'scene': readCourse().scenes.first['key']}),
    );
    final turn = await ask(
      http.MultipartRequest('POST', at('/conversations/${talk['id']}/turns'))
        ..fields['spoken_ms'] = '2000'
        ..files.add(http.MultipartFile.fromBytes('sound', Uint8List(16))),
    ).timeout(const Duration(seconds: 2));
    expect(turn['target'], 'Schön!');
    ears.heard.complete('ich habe ein bruder');
    await Future<void>.delayed(Duration.zero);
    expect(
      engine.store.row('select second_text from turn where id = ?', [
        turn['turn_id'],
      ])!['second_text'],
      'ich habe ein bruder',
    );
  });

  test('a slow device speaks with its own voice, if it has a German one', () async {
    Future<int> madeByMara(double pace, {required bool german}) async {
      final own = _Voice();
      final voice = QuickVoice(
        own,
        Future.value(pace),
        (text, language, {required slow}) async => german ? Uint8List(2) : null,
      );
      await voice.say('Hallo', 'de');
      return own.said;
    }

    expect(await madeByMara(.2, german: true), 1);
    expect(await madeByMara(1.2, german: true), 0);
    expect(await madeByMara(1.2, german: false), 1);
  });

  test('a text is spoken sentence by sentence', () {
    expect(inSentences('Hallo Anna, schön! Woher kommst du? Ja.'), [
      'Hallo Anna, schön!',
      'Woher kommst du? Ja.',
    ]);
    expect(inSentences('Ja! Das ist gut.'), ['Ja! Das ist gut.']);
    expect(inSentences('Brot'), ['Brot']);
  });
}
