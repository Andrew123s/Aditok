// Tries Mara with real AI services in every language and says how long each answer took:
// ADITOK_GROQ_KEY=... flutter test tool/live_test.dart
// It needs about 40 requests of the first model, so not more than once or twice a day.
import 'dart:convert';
import 'dart:io';

import 'package:aditok/engine/engine.dart';
import 'package:aditok/engine/store.dart';
import 'package:flutter_test/flutter_test.dart' hide find;
import 'package:http/http.dart' as http;

import '../test/courses_test.dart' show find, shelf;
import '../test/engine_test.dart' show MemoryKeys, readCourseFile;

void main() {
  final groq = Platform.environment['ADITOK_GROQ_KEY'] ?? '';
  final out = StringBuffer();

  test(
    'Mara in every language',
    skip: groq.isEmpty,
    timeout: const Timeout(Duration(minutes: 20)),
    () async {
      final engine = Engine(
        store: Store(''),
        shelf: shelf,
        read: readCourseFile,
        http: http.Client(),
        keys: MemoryKeys({'groq': groq}),
      );
      await engine.open();

      /// One request, with its time. A refusal is written down and does not end the test.
      Future<dynamic> ask(String name, String path, Object? body, {bool form = false}) async {
        final address = Uri.parse('http://app/v1$path');
        final http.BaseRequest request = form
            ? (http.MultipartRequest('POST', address)..fields.addAll((body! as Map).cast()))
            : (http.Request('POST', address)..body = jsonEncode(body ?? {}));
        final clock = Stopwatch()..start();
        final reply = await http.Response.fromStream(await engine.send(request));
        final data = reply.bodyBytes.isEmpty ? null : jsonDecode(utf8.decode(reply.bodyBytes));
        out.writeln(
          '$name | ${clock.elapsedMilliseconds} ms | ${reply.statusCode} | ${jsonEncode(data)}',
        );
        return reply.statusCode == 200 ? data : null;
      }

      await ask('join', '/guest', {'display_name': 'Ada', 'age_confirmed': true});
      // What learners could say, with one typical mistake each.
      const said = {
        'en': ('A2', 'Yesterday I go to the cinema with my sister.'),
        'de': ('B1', 'Ich habe gestern mit meine Schwester im Kino gegangen.'),
        'fr': ('A2', "Hier, j'ai allé au cinéma avec ma sœur."),
        'es': ('A2', 'Ayer yo fue al cine con mi hermana.'),
        'cs': ('A2', 'Včera jsem byl v kině s moje sestra.'),
        'it': ('B1', 'Ieri ho andato al cinema con mia sorella.'),
        'pt': ('A2', 'Ontem eu foi ao cinema com minha irmã.'),
        'nl': ('B2', 'Gisteren ik ben naar de bioscoop gegaan.'),
        'zh': ('A2', '我昨天去电影院和我姐姐。'),
        'ja': ('A2', '昨日、姉と映画館に行きます。'),
        'ko': ('B1', '어제 언니하고 영화관에 가요.'),
        'ar': ('A2', 'أمس أنا ذهب إلى السينما مع أختي.'),
        'ru': ('B1', 'Вчера я ходил в кино с моя сестра.'),
        'tr': ('A2', 'Dün kız kardeşim ile sinemaya gidiyorum.'),
        'hi': ('A2', 'कल मैं अपनी बहन के साथ सिनेमा जाता हूँ।'),
        'sw': ('A2', 'Jana mimi ninaenda sinema na dada yangu.'),
      };
      for (final MapEntry(key: code, value: (level, sentence)) in said.entries) {
        await ask('$code start', '/enrolments', {'course_id': find(code).id, 'level': level});
        final talk = await ask('$code opening', '/conversations', {'scene': 'free'});
        final turn = await ask('$code TALK', '/conversations/${talk['id']}/turns', {
          'text': sentence,
        }, form: true);
        if (turn != null) await ask('$code CORRECTION', '/turns/${turn['turn_id']}/check', null);
        // Eight thousand tokens a minute are free.
        await Future<void>.delayed(const Duration(seconds: 12));
      }
      for (final code in const ['ja', 'es', 'ar']) {
        await ask('$code again', '/enrolments', {'course_id': find(code).id, 'level': 'B1'});
        await ask('$code LESSON', '/lessons', null);
        await ask('$code SCENE', '/scenes', {'wish': 'I call my landlord, the heating is broken'});
        await ask('$code PATH', '/path', {'wish': 'I start as a nurse in a hospital in May'});
        await ask('$code EXAM TASK', '/exam/task', null);
        await ask('$code EXAM SCENE', '/exam/scene', null);
        await Future<void>.delayed(const Duration(seconds: 30));
      }
      File('${Platform.environment['OUT'] ?? '.'}/live.txt').writeAsStringSync('$out');
    },
  );
}
