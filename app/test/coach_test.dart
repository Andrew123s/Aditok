import 'dart:convert';

import 'package:aditok/engine/course.dart';
import 'package:aditok/engine/store.dart';
import 'package:flutter_test/flutter_test.dart' hide find;
import 'package:http/http.dart' as http;

import 'courses_test.dart' show Learner, find, shelf;
import 'engine_test.dart' show readCourseFile;

/// An AI service that answers each kind of request with what the test gives.
Future<http.Response> Function(http.Request) scripted(
  Map<String, Object? Function(String system, String asked)> answers,
) => (request) async {
  final body = jsonDecode(request.body);
  final answer = answers[body['response_format']['json_schema']['name']]!(
    body['messages'][0]['content'],
    body['messages'].last['content'],
  );
  return http.Response.bytes(
    utf8.encode(
      jsonEncode({
        'choices': [
          {
            'message': {'content': jsonEncode(answer)},
          },
        ],
      }),
    ),
    200,
  );
};

void main() {
  test('a word of the course is explained without internet, in every script', () async {
    final me = Learner();
    await me.join();
    for (final (code, text, part, meaning) in [
      ('de', 'Ich habe einen Bruder.', 'Bruder', 'brother'),
      ('es', 'Mi hermano vive aquí.', 'hermano', 'brother'),
      ('ja', '水をください。', '水', 'water'),
      ('zh', '我喝水。', '水', 'water'),
      ('ru', 'Это мой брат.', 'брат', 'brother'),
      ('ar', 'هذا بيت كبير', 'بيت', 'house'),
    ]) {
      await me.choose(find(code), level: 'A1');
      final found = await me.ask('POST', '/meaning', {'text': text, 'at': text.indexOf(part)});
      expect(found['meaning'], contains(meaning), reason: '$code: $found');
      expect(found['ai'], isFalse);
    }
  });

  test('Mara helps with the language exchange, and nothing of it is kept', () async {
    final me = Learner(
      ai: scripted({
        'openers': (system, _) {
          expect(system, allOf(contains('French'), contains('food, music'), contains('A2')));
          return {
            'openers': [
              {'target': 'Tu aimes cuisiner ?', 'meaning': 'Do you like cooking?'},
            ],
          };
        },
      }),
    );
    await me.join();
    await me.choose(find('fr'), level: 'A2');
    final ideas = await me.ask('POST', '/exchange/help/ideas', {
      'topics': ['food', 'music'],
    });
    expect(ideas['openers'].single['target'], 'Tu aimes cuisiner ?');
    final before = await me.ask('GET', '/writings');
    // Without enough models nothing is claimed about the text.
    final checked = await me.ask('POST', '/exchange/help/check', {'text': 'Je aime le pain.'});
    expect(checked, containsPair('known', false));
    expect(await me.ask('GET', '/writings'), before);
  });

  test('another word is looked up in its sentence', () async {
    late String asked;
    final me = Learner(
      ai: scripted({
        'meaning': (system, sent) {
          asked = sent;
          return {'word': 'dormir', 'meaning': 'to sleep', 'note': 'past tense'};
        },
      }),
    );
    await me.join();
    await me.choose(find('fr'), level: 'A2');
    final found = await me.ask('POST', '/meaning', {'text': "Hier, j'ai zzdormi tard.", 'at': 11});
    expect(asked, "Hier, j'ai 【zzdormi】 tard.");
    expect(found, {'target': 'dormir', 'meaning': 'to sleep', 'note': 'past tense', 'ai': true});
  });

  test('a scene on request can be played, and is kept', () async {
    final me = Learner(
      ai: scripted({
        'scene': (system, wish) {
          expect(system, contains('Italian'));
          expect(wish, contains('landlord'));
          return {
            'title': 'Call the landlord',
            'goal': 'Get the heating repaired',
            'role': 'the landlord',
            'opening': 'Pronto, chi parla?',
            'meaning': 'Hello, who is speaking?',
          };
        },
        'talk': (system, _) {
          expect(system, contains('You are the landlord'));
          expect(system, contains('this variety of Italian: Italian Switzerland'));
          return {'target': 'Va bene.', 'meaning': 'All right.', 'goal_reached': true};
        },
      }),
    );
    await me.join();
    await me.choose(find('it'), level: 'B1');
    await me.ask('POST', '/enrolments', {
      'course_id': find('it').id,
      'variety': 'Italian Switzerland',
    });
    final scene = await me.ask('POST', '/scenes', {'wish': 'call my landlord, heating broken'});
    final talk = await me.ask('POST', '/conversations', {'scene': scene['key']});
    expect(talk['target'], 'Pronto, chi parla?');
    final said = await me.ask('GET', '/scenes');
    expect(said.first['title'], 'Call the landlord');
    final request = http.MultipartRequest(
      'POST',
      Uri.parse('http://app/v1/conversations/${talk['id']}/turns'),
    )..fields['text'] = 'Il riscaldamento non funziona.';
    final reply = await http.Response.fromStream(await me.engine.send(request));
    expect(jsonDecode(reply.body)['target'], 'Va bene.');
    await me.choose(find('es'), level: 'A1');
    expect((await me.ask('GET', '/scenes')).first['title'], isNot('Call the landlord'));
  });

  test('of the exercises an AI makes only those stay that another one solves', () async {
    Map<String, Object> question(int n) => {
      'meaning': 'Sentence $n',
      'before': 'a$n ',
      'right': 'r$n',
      'wrong_1': 'x$n',
      'wrong_2': 'y$n',
      'after': '.',
      'why': 'Because.',
    };
    final store = Store('');
    final me = Learner(
      store: store,
      ai: scripted({
        'exercises': (_, _) => {
          'questions': [for (var n = 1; n <= 8; n++) question(n)],
        },
        'solve': (_, asked) => {
          'answers': [
            for (var n = 1; n <= 8; n++)
              {
                'number': n,
                'option': n == 2 ? 'x2' : 'r$n',
                'only_one_fits': n != 3,
                'correct': n != 4,
              },
          ],
        },
      }),
    );
    await me.join();
    await me.choose(find('ko'), level: 'B1');
    final made = await me.ask('POST', '/lessons', <String, Object>{});
    final lesson = await me.ask('GET', '/lessons/${made['id']}');
    expect(
      [for (final a in lesson['activities']) a['body']['prompt']],
      [
        for (final n in [1, 5, 6, 7, 8]) 'Sentence $n',
      ],
    );
    // It is still there when the app is opened again, and an answer in it counts.
    final later = Learner(store: store);
    await later.engine.open();
    expect((await later.ask('GET', '/lessons')).single['id'], made['id']);
    final result = await later.ask('POST', '/attempts', {
      'attempts': [
        {
          'id': 'one',
          'activity_version_id': lesson['activities'][0]['version_id'],
          'answer': ['r1'],
          'duration_ms': 100,
          'device_time': DateTime.now().toUtc().toIso8601String(),
        },
      ],
    });
    expect(result['results'][0]['outcome'], 'correct');
    expect((await later.ask('GET', '/progress'))['lessons_done'], 0);
  });

  test('a path leads through units near the level', () async {
    final me = Learner(
      ai: scripted({
        'path': (_, asked) {
          final numbers = [
            for (final m in RegExp(r'^(\d+)\. ', multiLine: true).allMatches(asked))
              int.parse(m[1]!),
          ];
          return {
            'units': [
              for (final n in [999, ...numbers.take(6)]) {'number': n, 'why': 'It helps.'},
            ],
            'situations': [
              for (var n = 0; n < 3; n++) {'title': 'Talk $n', 'wish': 'Talk to a nurse.'},
            ],
          };
        },
      }),
    );
    await me.join();
    await me.choose(find('nl'), level: 'B2');
    expect((await me.ask('GET', '/path'))['path'], isNull);
    await me.ask('POST', '/path', {'wish': 'Work as a nurse in Utrecht'});
    final path = (await me.ask('GET', '/path'))['path'];
    expect(path['units'], hasLength(6));
    expect(path['situations'], hasLength(3));
    await me.ask('GET', '/lessons/${path['units'][0]['lesson_id']}');
  });

  test('every language has exam practice at every level, marked at the end', () async {
    final me = Learner();
    await me.join();
    for (final code in [
      'en', 'de', 'fr', 'es', 'cs', 'it', 'pt', 'nl', 'zh', 'ja', 'ko', 'ar', 'ru', 'tr', 'hi', //
      'sw',
    ]) {
      final course = find(code);
      for (final level in course.levels) {
        await me.choose(course, level: level);
        final exam = await me.ask('POST', '/exam');
        final parts = exam['parts'] as List;
        expect(parts, hasLength(level == 'Pre-A1' ? greaterThan(0) : 3), reason: '$code $level');
        final questions = [for (final p in parts) ...p['activities'] as List];
        // With the colon, because "answer" is also a word to learn.
        expect(jsonEncode(questions), isNot(contains('"answer":')));
        if (level != 'C1') continue;
        final result = await me.ask('POST', '/exam/answers', {
          'attempts': [
            for (final (n, q) in questions.indexed)
              {
                'id': '$code-$n',
                'activity_version_id': q['version_id'],
                'answer': n == 0 ? <String>[] : [q['body']['options']?[0] ?? 'x'],
                'duration_ms': 1000,
                'device_time': DateTime.now().toUtc().toIso8601String(),
              },
          ],
        });
        final total = (result['parts'] as List).fold<int>(0, (sum, p) => sum + p['of'] as int);
        expect(total, questions.length);
        final right = (result['parts'] as List).fold<int>(0, (sum, p) => sum + p['right'] as int);
        expect(result['mistakes'], hasLength(total - right));
        expect((await me.ask('GET', '/exam'))['results'], hasLength(1));
      }
    }
  }, timeout: const Timeout(Duration(minutes: 3))); // It opens all 16 courses.

  test('every language has whole exams from B1 to C2, and they can be taken', () async {
    for (final course in shelf.where((c) => c.languageCode != 'en' || c.file.contains('from-sw'))) {
      final own = await Course.open(course.file, readCourseFile);
      for (final level in ['B1', 'B2', 'C1', 'C2']) {
        final me = Learner();
        await me.join();
        await me.choose(course, level: level);
        final info = await me.ask('GET', '/exam'), mock = info['mocks'][0];
        final kinds = {for (final t in mock['tasks']) t['kind']};
        expect(kinds, {
          if (info['writes']) 'write',
          if (info['speaks']) 'speak',
        }, reason: '${course.file} $level');
        final parts = (await me.ask('POST', '/exam', {'mock': mock['id']}))['parts'] as List;
        for (final p in parts.where((p) => p['key'] == 'listening')) {
          for (final q in p['activities']) {
            final long = own.byVersion[q['version_id']]!.body['speech'].length > 400;
            if (long) expect(q['body']['sounds'], greaterThan(4), reason: '${course.file} $level');
          }
        }
        final result = await me.ask('POST', '/exam/answers', {
          'attempts': [
            for (final p in parts)
              for (final q in p['activities'])
                {
                  'id': q['version_id'],
                  'activity_version_id': q['version_id'],
                  'answer': own.byVersion[q['version_id']]!.body['answer'],
                  'duration_ms': 1000,
                  'device_time': DateTime.now().toUtc().toIso8601String(),
                },
          ],
        });
        expect(
          [for (final p in result['parts']) (p['title'], p['right'], p['of'])],
          [for (final p in parts) (p['title'], p['activities'].length, p['activities'].length)],
          reason: '${course.file} $level',
        );
      }
    }
  }, timeout: const Timeout(Duration(minutes: 10))); // It takes 64 exams.

  test('a whole exam has the parts of the real one, and only right answers count', () async {
    final me = Learner(), course = find('de');
    await me.join();
    await me.choose(course, level: 'B1');
    final own = await Course.open(course.file, readCourseFile);
    final mock = (await me.ask('GET', '/exam'))['mocks'][0];
    expect(
      [for (final t in mock['tasks']) t['kind']],
      [
        'write', 'write', 'write', 'speak', 'speak', 'speak', //
      ],
    );
    final parts = (await me.ask('POST', '/exam', {'mock': mock['id']}))['parts'] as List;
    expect(
      [for (final p in parts) (p['key'], p['minutes'], p['activities'].length)],
      [('reading', 65, 30), ('listening', 40, 30)],
    );
    final questions = [for (final p in parts) ...p['activities'] as List];
    expect(jsonEncode(questions), isNot(contains('"answer":')));
    // A long recording comes in pieces, so that it starts at once.
    expect(questions.last['body']['sounds'], greaterThan(20));
    final result = await me.ask('POST', '/exam/answers', {
      'attempts': [
        for (final (n, q) in questions.indexed)
          {
            'id': 'mock-$n',
            'activity_version_id': q['version_id'],
            'answer': n == 0 ? <String>[] : own.byVersion[q['version_id']]!.body['answer'],
            'duration_ms': 1000,
            'device_time': DateTime.now().toUtc().toIso8601String(),
          },
      ],
    });
    expect([for (final p in result['parts']) (p['right'], p['of'])], [(29, 30), (30, 30)]);
  });
}
