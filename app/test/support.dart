import 'dart:convert';
import 'dart:io';

import 'package:aditok/api.dart';
import 'package:aditok/main.dart';
import 'package:aditok/session.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

class MemoryTokens implements TokenStore {
  MemoryTokens([this.token]);

  String? token;

  @override
  Future<String?> read() async => token;

  @override
  Future<void> write(String? value) async => token = value;
}

/// Answers like the backend does for a two-exercise course.
class FakeServer {
  bool offline = false, missed = false, deleted = false;
  int loseReplies = 0;
  final attempts = <Json>[];
  final calls = <String>[];

  static const _exercises = [
    {
      'id': 'a1',
      'version_id': 'v1',
      'kind': 'build',
      'done': false,
      'body': {
        'prompt': 'I have a brother.',
        'tiles': ['habe', 'ein', 'Ich', 'Bruder', 'einen', 'eine'],
        'end': '.',
        'word': {'text': 'der Bruder', 'ipa': 'ˈbʁuːdɐ'},
      },
    },
    {
      'id': 'a2',
      'version_id': 'v2',
      'kind': 'choose',
      'done': false,
      'body': {
        'prompt': 'He has a child.',
        'before': 'Er hat ',
        'after': ' Kind.',
        'options': ['ein', 'einen', 'eine'],
      },
    },
  ];
  static const _right = {'v1': 'Ich habe einen Bruder', 'v2': 'ein'};

  Future<http.Response> _handle(http.Request request) async {
    if (offline) throw http.ClientException('offline');
    final call = '${request.method} ${request.url.path}';
    calls.add(call);
    final body = request.body.isEmpty ? null : jsonDecode(request.body);
    Object? reply;
    switch (call) {
      case 'POST /v1/guest':
        reply = {'token': 'token'};
      case 'GET /v1/me' when deleted:
        return http.Response('{"code": "no_profile"}', 401);
      case 'GET /v1/me':
        reply = {'display_name': 'Ada'};
      case 'GET /v1/me/export':
        reply = {'profile': []};
      case 'DELETE /v1/me':
        return http.Response('', 204);
      case 'GET /v1/courses':
        reply = [
          {'id': 'c1'},
        ];
      case 'POST /v1/enrolments':
        reply = {'id': 'e1'};
      case 'GET /v1/home':
        reply = {
          'missed': missed
              ? {
                  'activity_id': 'a2',
                  'lesson_id': 'l1',
                  'minutes': 5,
                  'before': 'Ich habe ein',
                  'after': ' Bruder.',
                  'times_this_week': 4,
                }
              : null,
          'next_lesson': {
            'id': 'l1',
            'title': 'Einen, eine or ein',
            'minutes': 5,
            'exercises_left': 2,
          },
          'lessons_done': 1,
          'lessons_total': 2,
        };
      case 'GET /v1/courses/c1':
        reply = {
          'units': [
            {
              'title': 'Introduce yourself',
              'example': 'Ich heiße Anna.',
              'cefr': 'A1',
              'state': 'done',
              'lessons': [
                {'id': 'l0', 'title': 'Say your name', 'minutes': 4, 'done': true},
              ],
            },
            {
              'title': 'Talk about your family',
              'example': 'Ich habe einen Bruder.',
              'cefr': 'A1',
              'state': 'current',
              'lessons': [
                {'id': 'l1', 'title': 'Einen, eine or ein', 'minutes': 5, 'done': false},
              ],
            },
          ],
        };
      case 'GET /v1/lessons/l1':
        reply = {
          'title': 'Einen, eine or ein',
          'unit_title': 'Talk about your family',
          'activities': _exercises,
        };
      case 'POST /v1/attempts':
        final attempt = body['attempts'][0] as Json;
        attempts.add(attempt);
        if (loseReplies > 0) {
          loseReplies--;
          throw http.ClientException('connection lost');
        }
        final right =
            (attempt['answer'] as List).join(' ') == _right[attempt['activity_version_id']];
        reply = {
          'results': [
            {
              'outcome': right ? 'correct' : 'form',
              'message': right
                  ? 'Right. After haben, der words take einen.'
                  : 'The order is right. Bruder is a der word, so which form follows habe?',
            },
          ],
        };
      default:
        return http.Response('{"code": "not_found"}', 404);
    }
    return http.Response.bytes(utf8.encode(jsonEncode(reply)), 200);
  }

  Session session({String? token = 'token'}) {
    SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
    return Session(
      api: Api(Uri.parse('http://test'), MockClient(_handle)),
      tokens: MemoryTokens(token),
      settings: SharedPreferencesAsync(),
    );
  }
}

Future<void> loadFonts() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  const families = {
    'Fraunces': ['Fraunces.ttf', 'Fraunces-Italic.ttf'],
    'Archivo': ['Archivo.ttf'],
    'IBM Plex Mono': ['IBMPlexMono-Medium.ttf'],
  };
  for (final MapEntry(key: name, value: files) in families.entries) {
    final loader = FontLoader(name);
    for (final file in files) {
      loader.addFont(rootBundle.load('assets/fonts/$file'));
    }
    await loader.load();
  }
  final root = Platform.environment['FLUTTER_ROOT'];
  final icons = File('$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
  if (icons.existsSync()) {
    final loader = FontLoader('MaterialIcons')
      ..addFont(icons.readAsBytes().then((bytes) => ByteData.sublistView(bytes)));
    await loader.load();
  }
}

Future<void> openApp(
  WidgetTester tester,
  Session session, {
  Size size = const Size(390, 844),
  double textScale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearAllTestValues);
  await tester.pumpWidget(AditokApp(session: session));
  await session.start();
  await tester.pumpAndSettle();
}

/// Scrolls to something and taps it.
Future<void> press(WidgetTester tester, String label) async {
  await tester.pumpAndSettle();
  final shown = find.text(label).hitTestable();
  final target = shown.evaluate().isEmpty ? find.text(label).last : shown.last;
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}
