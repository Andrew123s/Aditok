import 'dart:convert';
import 'dart:io';

import 'package:aditok/engine/course.dart';
import 'package:aditok/engine/engine.dart';
import 'package:aditok/engine/marking.dart';
import 'package:aditok/engine/store.dart';
import 'package:aditok/engine/swahili.dart';
import 'package:aditok/engine/tongue.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqlite3/sqlite3.dart';

import 'engine_test.dart' show MemoryKeys, readCourseFile;

final shelf = CourseInfo.read(File('assets/course/courses.json').readAsStringSync());
CourseInfo find(String code) => shelf.firstWhere((c) => c.languageCode == code);

/// The app's engine with every course, and a learner who has chosen none yet.
class Learner {
  Learner({Store? store, Future<http.Response> Function(http.Request)? ai})
    : engine = Engine(
        store: store ?? Store(''),
        shelf: shelf,
        read: readCourseFile,
        http: MockClient(ai ?? (_) async => http.Response('', 500)),
        keys: MemoryKeys({if (ai != null) 'groq': 'test'}),
      );

  final Engine engine;
  int _attempts = 0;

  Future<dynamic> ask(String method, String path, [Object? body]) async {
    final request = http.Request(method, Uri.parse('http://app/v1$path'));
    if (body != null) request.body = jsonEncode(body);
    final reply = await http.Response.fromStream(await engine.send(request));
    expect(reply.statusCode, 200, reason: '$method $path: ${reply.body}');
    return reply.bodyBytes.isEmpty ? null : jsonDecode(utf8.decode(reply.bodyBytes));
  }

  Future<void> join() async {
    await engine.open();
    await ask('POST', '/guest', {'display_name': 'Ada', 'age_confirmed': true});
  }

  Future<dynamic> choose(CourseInfo course, {String? level}) =>
      ask('POST', '/enrolments', {'course_id': course.id, 'level': ?level});

  Future<Map<String, dynamic>> submit(Activity a, List<String> answer) async =>
      (await ask('POST', '/attempts', {
        'attempts': [
          {
            'id': 'attempt-${_attempts++}',
            'activity_version_id': a.versionId,
            'answer': answer,
            'duration_ms': 4000,
            'device_time': DateTime.now().toUtc().toIso8601String(),
          },
        ],
      }))['results'][0];
}

void main() {
  test('sixteen languages can be learned, and English from each of the others', () {
    final taught = {for (final c in shelf) c.languageCode};
    expect(taught, {
      'en', 'de', 'fr', 'es', 'cs', 'it', 'pt', 'nl', 'zh', 'ja', 'ko', 'ar', 'ru', 'tr', 'hi', //
      'sw',
    });
    expect({
      for (final c in shelf)
        if (c.languageCode == 'en') c.taughtIn,
    }, taught.difference({'en'}));
    for (final c in shelf) {
      expect(c.levels, ['Pre-A1', 'A1', 'A2', 'B1', 'B2', 'C1', 'C2'], reason: c.file);
    }
  });

  for (final info in shelf) {
    test('${info.file}: every level can be the start, and right answers count', () async {
      final course = await Course.open(info.file, readCourseFile);
      expect(course.id, info.id);
      final learner = Learner();
      await learner.join();
      for (final level in info.levels) {
        await learner.choose(info, level: level);
        final home = await learner.ask('GET', '/home');
        expect(home['level'], level);
        final first = course.units.firstWhere((u) => u.cefr == level);
        expect(home['next_lesson']['id'], first.lessons.first.id);
        final lesson = await learner.ask('GET', '/lessons/${first.lessons.first.id}');
        expect(lesson['activities'], isNotEmpty);
        final map = await learner.ask('GET', '/courses/${info.id}');
        final current = (map['units'] as List).singleWhere((u) => u['state'] == 'current');
        expect(current['id'], first.id);
      }
      expect(await learner.ask('GET', '/scenes'), isNotEmpty);

      // Two questions of every unit place somebody at any level.
      final questions = (await learner.ask('GET', '/placement'))['questions'] as List;
      expect({for (final q in questions) q['unit']}.length, greaterThan(38), reason: info.name);
      expect({for (final q in questions) q['cefr']}, info.levels.toSet());

      for (final a in course.activities) {
        final right = (a.body['answer'] as List).cast<String>();
        expect(mark(a.kind, a.body, right, course.tongue).outcome, 'correct');
        final String? spelled = a.body['spelled'];
        if (a.kind == 'type' || a.kind == 'dictate') {
          final typed = right.single.replaceAll(RegExp(r'[.!?。！？؟।]+$'), '').toLowerCase();
          final where = '${info.file} $right';
          expect(mark(a.kind, a.body, [typed], course.tongue).outcome, 'correct', reason: where);
          if (spelled != null && spelled.isNotEmpty) {
            expect(
              mark(a.kind, a.body, [Tongue.bare(spelled)], course.tongue).outcome,
              'correct',
              reason: '$where $spelled',
            );
          }
          expect(
            mark(a.kind, a.body, ['x'], course.tongue).outcome,
            isNot('correct'),
            reason: where,
          );
        }
      }
    });
  }

  test('Arabic words in an English explanation keep their places', () async {
    final arabic = await Course.open(find('ar').file, readCourseFile);
    final lesson = arabic.lessons.firstWhere((x) => x.title == 'Verbs that change in the middle');
    expect(lesson.intro['text'], contains('\u2068قام\u2069 becomes \u2068قمت\u2069, \u2068نام'));
  });

  test('each language keeps its own progress, words and history', () async {
    final learner = Learner();
    await learner.join();
    final french = await Course.open(find('fr').file, readCourseFile);
    await learner.choose(find('fr'), level: 'B1');
    final lesson = french.units.firstWhere((u) => u.cefr == 'B1').lessons.first;
    for (final a in lesson.activities) {
      expect((await learner.submit(a, (a.body['answer'] as List).cast()))['outcome'], 'correct');
    }
    await learner.ask('POST', '/words', {'target': 'la mer', 'meaning': 'sea'});
    await learner.ask('POST', '/memories', {'text': 'Has a brother called Tom'});
    final before = await learner.ask('GET', '/progress');
    expect(before['lessons_done'], 1);
    expect(before['xp'], greaterThan(0));
    final words = await learner.ask('GET', '/words');
    expect([for (final w in words) w['target']], contains('la mer'));

    await learner.choose(find('ja'), level: 'Pre-A1');
    final japanese = await learner.ask('GET', '/progress');
    expect(japanese['lessons_done'], 0);
    expect(japanese['xp'], 0);
    expect(await learner.ask('GET', '/words'), isEmpty);
    expect((await learner.ask('GET', '/home'))['level'], 'Pre-A1');
    // Mara still knows the person.
    expect(await learner.ask('GET', '/memories'), hasLength(1));

    await learner.choose(find('fr'));
    expect(await learner.ask('GET', '/progress'), before);
    expect(await learner.ask('GET', '/words'), hasLength(words.length));
    final shown = {for (final c in await learner.ask('GET', '/courses')) c['id']: c};
    expect(shown[find('fr').id]['current'], true);
    expect(shown[find('fr').id]['level'], 'B1');
    expect(shown[find('ja').id]['begun'], true);
    expect(shown[find('ko').id]['begun'], false);

    // It is the same after closing the app.
    final again = Learner(store: learner.engine.store);
    await again.engine.open();
    expect(await again.ask('GET', '/progress'), before);
  });

  test('the level can be changed at any time and keeps what was done', () async {
    final learner = Learner();
    await learner.join();
    await learner.choose(find('es'), level: 'C1');
    final spanish = await Course.open(find('es').file, readCourseFile);
    final lesson = spanish.units.firstWhere((u) => u.cefr == 'C1').lessons.first;
    for (final a in lesson.activities) {
      await learner.submit(a, (a.body['answer'] as List).cast());
    }
    await learner.choose(find('es'), level: 'A1');
    expect((await learner.ask('GET', '/home'))['level'], 'A1');
    await learner.choose(find('es'), level: 'C1');
    expect((await learner.ask('GET', '/home'))['lessons_done'], 1);
    final practice = await learner.ask('GET', '/practice?skill=mixed');
    expect(practice['activities'], hasLength(8));
  });

  test('a placement test finds the level from a few answers', () async {
    final learner = Learner();
    await learner.join();
    await learner.choose(find('it'));
    final italian = await Course.open(find('it').file, readCourseFile);
    final questions = (await learner.ask('GET', '/placement'))['questions'] as List;
    String right(dynamic q) => italian.byVersion[q['version_id']]!.body['answer'][0];
    final b2 = italian.units.firstWhere((u) => u.cefr == 'B2').position;
    final answers = {
      for (final q in questions)
        if (const [-8, -3, -1].contains(q['unit'] - b2))
          q['version_id']: right(q)
        else if (const [0, 5].contains(q['unit'] - b2))
          q['version_id']: '',
    };
    final found = await learner.ask('POST', '/placement', {'answers': answers});
    expect(found['cefr'], 'B2');
    expect((await learner.ask('GET', '/home'))['level'], 'B2');
  });

  test('Mara is asked for the chosen language and level', () async {
    final asked = <String>[];
    final learner = Learner(
      ai: (request) async {
        asked.add(request.body);
        final data = {'target': 'はい。', 'meaning': 'Yes.', 'goal_reached': false};
        return http.Response(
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
      },
    );
    await learner.join();
    await learner.choose(find('ja'), level: 'C1');
    final talk = await learner.ask('POST', '/conversations', {'scene': 'cafe'});
    final request = http.MultipartRequest(
      'POST',
      Uri.parse('http://app/v1/conversations/${talk['id']}/turns'),
    )..fields['text'] = 'コーヒーをお願いします。';
    await learner.engine.send(request);
    expect(asked.single, contains('Speak only Japanese'));
    expect(asked.single, contains('CEFR C1'));
    expect(asked.join(), isNot(contains('German')));
  });

  test('marking knows each script', () {
    Mark typed(String code, String right, String answer, {String spelled = '', Map? gap}) => mark(
      'type',
      {
        'answer': [right],
        'focus': 1,
        'hint': 'Hint.',
        'praise': 'Right.',
        'spelled': spelled,
        'gap': ?gap,
      },
      [answer],
      Tongue(code, ''),
    );
    expect(typed('fr', 'Je préfère le thé.', 'je prefere le the').outcome, 'correct');
    expect(
      typed('fr', 'Je préfère le thé.', 'je prefere le the').message,
      'Right. It is written: Je préfère le thé.',
    );
    expect(typed('fr', 'Je préfère le thé.', 'Je préfères le thé').outcome, 'form');
    expect(typed('en', "I don't know.", 'i dont know').outcome, 'correct');
    expect(typed('tr', 'İyi akşamlar.', 'iyi aksamlar').outcome, 'correct');
    expect(typed('ru', 'Всё хорошо.', 'все хорошо').outcome, 'correct');
    expect(typed('ar', 'أنا طالب.', 'انا طالب').outcome, 'correct');
    expect(typed('hi', 'मैं यहाँ हूँ।', 'मैं यहां हूं').outcome, 'correct');
    expect(typed('hi', 'मैं यहाँ हूँ।', 'मैं यह हूँ').outcome, 'form');
    const watashi = 'watashi wa gakkō e ikimasu.';
    for (final answer in ['わたしはがっこうへいきます', 'watashi wa gakkou e ikimasu', '私は 学校へ行きます']) {
      expect(typed('ja', '私は学校へ行きます。', answer, spelled: watashi).outcome, 'correct');
    }
    final gap = {'before': '私は学校', 'after': '行きます。'};
    expect(typed('ja', '私は学校へ行きます。', '私は学校を行きます', gap: gap).outcome, 'form');
    expect(
      typed('zh', '你叫什么？', '你叫甚么', spelled: 'nǐ jiào shénme?').message,
      'Almost. Look at sign 3 again: 甚',
    );
    expect(typed('zh', '你叫什么？', 'ni jiao shenme', spelled: 'nǐ jiào shénme?').outcome, 'correct');
  });

  test('Swahili is spoken as it is written', () {
    expect(swahiliSounds("Ng'ombe 25 za njia."), 'ŋˈombe iʃirˈini na tˈano za ɲɟˈia.');
  });

  test('a longer course does not move the place where a learner started', () async {
    // Positions of the first unit of each level in version 0.11.0.
    for (final (code, a1, a2) in [('de', 4, 16), ('sw', 4, 15)]) {
      for (final (old, level) in [(0, 'Pre-A1'), (a1, 'A1'), (a2, 'A2'), (a2 + 36, 'B2')]) {
        final store = Store('');
        final learner = Learner(store: store);
        await learner.join();
        await learner.choose(find(code));
        store.run('update enrolment set start = null, first_unit = ?', [old]);
        // Asked twice, because the first time translates the position.
        for (var i = 0; i < 2; i++) {
          expect((await learner.ask('GET', '/home'))['level'], level, reason: '$code $old');
        }
        final units = (await learner.ask('GET', '/courses/${find(code).id}'))['units'] as List;
        final before = units[units.indexWhere((u) => u['state'] == 'current') - (old == 0 ? 0 : 1)];
        expect(before['state'], old == 0 ? 'current' : 'skipped');
        store.close();
      }
    }
  });

  test('the record of the German-only version is kept', () async {
    final folder = Directory.systemTemp.createTempSync();
    final path = '${folder.path}/old.db';
    final german = find('de');
    sqlite3.open(path)
      ..execute(File('test/store-1.sql').readAsStringSync())
      ..execute('update enrolment set course_id = ?', [german.id])
      ..close();
    final learner = Learner(store: Store(path));
    await learner.engine.open();
    expect((await learner.ask('GET', '/home'))['level'], 'A1');
    final word = (await learner.ask('GET', '/words')).single;
    expect((word['target'], word['meaning']), ('der Bruder', 'brother'));
    final talk = (await learner.ask('GET', '/conversations')).single;
    final report = await learner.ask('GET', '/conversations/${talk['id']}');
    expect(report['report']['words'], [
      {'target': 'die Tante', 'meaning': 'aunt'},
    ]);
    expect(report['turns'].single['meaning'], 'Hello!');
    learner.engine.store.close();
    folder.deleteSync(recursive: true);
  });
}
