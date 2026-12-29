import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:aditok/api.dart';
import 'package:aditok/engine/course.dart';
import 'package:aditok/engine/engine.dart';
import 'package:aditok/engine/packs.dart';
import 'package:aditok/main.dart';
import 'package:aditok/screens/nav.dart';
import 'package:aditok/server.dart';
import 'package:aditok/line.dart';
import 'package:aditok/session.dart';
import 'package:aditok/sound.dart';
import 'package:flutter/widgets.dart' show ColoredBox, Widget;
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show Listenable;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Navigator, NavigatorState, Scrollable;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

class MemoryTokens implements TokenStore {
  MemoryTokens([this.token]);

  String? token;

  @override
  Future<String?> saved() async => token;

  @override
  Future<void> save(String? value) async => token = value;
}

class FakeSounds implements Sounds {
  bool allowed = true, recording = false;
  int played = 0;
  Uint8List recorded = Uint8List(44);

  @override
  Future<void> play(List<Future<Uint8List> Function()> sounds) async {
    for (final make in sounds) {
      await make();
    }
    played++;
  }

  @override
  Future<void> stop() async {}

  @override
  Future<bool> record() async => recording = allowed;

  final heard = StreamController<double>.broadcast();

  @override
  Stream<double> get loudness => heard.stream;

  @override
  Future<Recording?> finish() async {
    if (!recording) return null;
    recording = false;
    return Recording(recorded, const Duration(seconds: 3));
  }
}

class FakeLine extends CallLine {
  FakeLine() {
    last = this;
  }

  static FakeLine? last;
  static bool allowed = true;

  String? ticket;
  bool left = false;

  @override
  bool together = false, lost = false, searching = false, microphone = false, camera = false;

  void change(void Function() work) {
    work();
    notifyListeners();
  }

  @override
  Future<void> connect(String url, String ticket) async => this.ticket = '$url $ticket';

  @override
  Future<void> setMicrophone(bool on) async => change(() => microphone = on);

  @override
  Future<void> setCamera(bool on) async {
    if (!allowed) throw const LineProblem('Aditok cannot use the camera.');
    change(() => camera = on);
  }

  @override
  Future<void> turnCamera() async {}

  @override
  Future<void> hangUp() async => left = true;

  @override
  Widget? get partnerPicture => together ? const ColoredBox(color: Color(0xFF557755)) : null;

  @override
  Widget? get myPicture => camera ? const ColoredBox(color: Color(0xFF775555)) : null;
}

/// Answers like the backend does for a two-exercise course.
class FakeServer {
  bool offline = false, missed = false, deleted = false;
  int loseReplies = 0;
  final sounds = FakeSounds();
  final attempts = <Json>[];
  final calls = <String>[];
  bool mara = true, clearSpeech = true;

  /// Real replies of the backend, for the parts that do not depend on what a test does.
  static final replies = jsonDecode(File('test/replies.json').readAsStringSync()) as Json;
  final Json _me = {
    'display_name': 'Ada',
    'streaks_on': true,
    'xp_on': true,
    'keep_history': true,
    'slow_speech': false,
    'immersion': false,
    'corrections': 'immediate',
  };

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
    final json = request.headers['content-type']?.startsWith('application/json') ?? false;
    final body = json ? jsonDecode(request.body) : null;
    if (request.url.path == '/v1/speech' || request.url.path.endsWith('/sound')) {
      return http.Response.bytes(List.filled(44, 0), 200);
    }
    Object? reply;
    switch (call) {
      case 'POST /v1/guest':
        reply = {'token': 'token'};
      case 'GET /v1/health':
        reply = {'status': 'ok'};
      case 'GET /v1/me' when deleted:
        return http.Response('{"code": "no_profile"}', 401);
      case 'GET /v1/me':
        reply = _me;
      case 'GET /v1/me/export':
        reply = {'profile': []};
      case 'DELETE /v1/me':
        return http.Response('', 204);
      case 'GET /v1/courses':
        reply = [
          {
            'id': 'c1',
            'language_code': 'de',
            'name': 'German',
            'own_name': 'Deutsch',
            'taught_in_name': 'English',
            'taught_in_own': 'English',
            'articles': ['der', 'die', 'das'],
            'levels': ['Pre-A1', 'A1', 'A2'],
            'current': true,
            'begun': true,
            'level': 'A1',
            'lessons_done': 1,
            'lessons_total': 2,
          },
        ];
      case 'POST /v1/enrolments':
        reply = {'id': 'e1'};
      case 'PATCH /v1/me':
        reply = _me..addAll(body);
      case 'GET /v1/abilities':
        reply = {
          for (final key in ['mara', 'corrections', 'hears', 'speaks', 'sees']) key: mara,
        };
      case 'GET /v1/home':
        reply = {
          'today': {'minutes_today': 5, 'minutes_goal': 15, 'streak': 2, 'xp': 40},
          'words_due': 0,
          'weak': [],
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
              if (attempt['help_used'] == true && !right) 'solution': 'Ich habe einen Bruder.',
              'message': right
                  ? 'Right. After haben, der words take einen.'
                  : 'The order is right. Bruder is a der word, so which form follows habe?',
            },
          ],
        };
      default:
        reply = _recorded(call);
        if (reply == null) return http.Response('{"code": "not_found"}', 404);
    }
    return http.Response.bytes(utf8.encode(jsonEncode(reply)), 200);
  }

  Object? _recorded(String call) {
    final [method, path] = call.split(' ');
    final part = path.split('/').skip(2).toList();
    final name = switch ((method, part)) {
      ('GET', ['words', 'due']) => 'due',
      ('GET', ['conversations']) => 'talks',
      ('GET', ['conversations', _]) || ('POST', ['conversations', _, 'end']) => 'report',
      ('POST', ['conversations']) => 'talk',
      ('POST', ['conversations', _, 'help']) => 'help',
      ('POST', ['conversations', _, 'turns']) => 'turn',
      ('POST', ['turns', _, 'check']) => 'check',
      ('POST', ['turns', _, 'corrections', _, 'again']) => 'again',
      ('POST', ['turns', _, 'dispute']) => 'nothing',
      ('POST', ['writings']) => 'writing',
      ('POST', ['placement']) => 'placed',
      ('POST', ['placement', 'check']) => 'wrong',
      ('POST', ['words', _, 'review']) || ('POST', ['words']) => 'nothing',
      ('GET', [final only]) => only,
      _ => '',
    };
    return switch (name) {
      'nothing' => <String, Object>{},
      'placed' => {'first_unit': 1, 'title': 'Numbers and details'},
      'wrong' => {'right': false},
      'again' => {'heard': 'Ich habe einen Bruder.', 'right': true},
      'turn' when !clearSpeech => {'unclear': true},
      _ => replies[name],
    };
  }

  Session session({String? token = 'token'}) {
    SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
    return Session(
      api: Api(MockClient(_handle)),
      server: FixedServer(Uri.parse('http://test')),
      tokens: MemoryTokens(token),
      settings: SharedPreferencesAsync(),
      sounds: sounds,
    );
  }
}

/// The app as it is on a phone, without a server and without internet.
class PhoneServer implements Server, TokenStore {
  PhoneServer(this.engine, [this.packs]);

  final Engine engine;

  @override
  final Packs? packs;

  @override
  Listenable get news => engine.sync;

  @override
  bool get isOwn => true;

  @override
  Future<Uri> find() async {
    await engine.open();
    return Uri.parse('http://aditok');
  }

  @override
  Future<String?> saved() async => engine.hasLearner ? 'here' : null;

  @override
  Future<void> save(String? token) async {}
}

Session phoneSession(Engine engine, [Packs? packs]) {
  Course.aside = (work) async => work();
  SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
  final here = PhoneServer(engine, packs);
  return Session(
    api: Api(engine),
    server: here,
    tokens: here,
    settings: SharedPreferencesAsync(),
    sounds: FakeSounds(),
    newLine: FakeLine.new,
  );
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

/// Opens a main area, whether or not the bar at the bottom has room for it.
Future<void> go(WidgetTester tester, Area area) async {
  Nav.of(tester.element(find.byType(AreaPage))).open(area);
  await tester.pumpAndSettle();
}

/// Closes the screen on top.
Future<void> back(WidgetTester tester) async {
  tester.state<NavigatorState>(find.byType(Navigator).first).pop();
  await tester.pumpAndSettle();
}

/// Scrolls to something and taps it.
Future<void> press(WidgetTester tester, String label) async {
  await tester.pumpAndSettle();
  if (find.text(label).evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      find.text(label),
      200,
      scrollable: find.byType(Scrollable).last,
    );
  }
  final shown = find.text(label).hitTestable();
  final target = shown.evaluate().isEmpty ? find.text(label).last : shown.last;
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}
