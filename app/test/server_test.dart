import 'package:aditok/api.dart';
import 'package:aditok/engine/engine.dart';
import 'package:aditok/engine/store.dart';
import 'package:aditok/screens/nav.dart';
import 'package:aditok/server.dart';
import 'package:aditok/session.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'engine_test.dart' show MemoryKeys, germanA1, readCourse, readCourseFile;
import 'support.dart';

/// The app as it is on a phone, without a server and without internet.
class _Phone implements Server, TokenStore {
  _Phone(this.engine);

  final Engine engine;

  @override
  bool get isOwn => true;

  @override
  Future<Uri> find() async => Uri.parse('http://aditok');

  @override
  Future<String?> saved() async => engine.hasLearner ? 'here' : null;

  @override
  Future<void> save(String? token) async {}
}

void main() {
  setUpAll(loadFonts);

  late MemoryKeys keys;
  late bool online;

  Session phone(Store store) {
    SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
    final internet = MockClient(
      (request) async => online
          ? http.Response('{}', request.headers['authorization'] == 'Bearer good' ? 200 : 401)
          : throw http.ClientException('offline'),
    );
    final here = _Phone(
      Engine(store: store, shelf: [germanA1], read: readCourseFile, http: internet, keys: keys),
    );
    return Session(
      api: Api(here.engine),
      server: here,
      tokens: here,
      settings: SharedPreferencesAsync(),
      sounds: FakeSounds(),
    );
  }

  setUp(() {
    keys = MemoryKeys();
    online = false;
  });

  testWidgets('a phone alone joins, keeps the record, and forgets it on request', (tester) async {
    final store = Store('');
    final session = phone(store);
    await openApp(tester, session);
    expect(session.stage, Stage.signedOut);
    await session.join(name: 'Ada', goal: 'Travel', minutes: 10);
    await tester.pumpAndSettle();
    expect(find.text('Your next lesson'), findsOneWidget);
    for (final area in Area.values) {
      await go(tester, area);
      expect(tester.takeException(), isNull, reason: '$area');
    }

    final again = phone(store);
    await again.start();
    expect((again.stage, again.name), (Stage.ready, 'Ada'));
    await again.deleteAccount();
    expect(again.stage, Stage.signedOut);
    expect(store.rows('select * from enrolment'), isEmpty);
  });

  testWidgets('a key is tried before it is kept, and lets Mara talk', (tester) async {
    final session = phone(Store(''));
    await openApp(tester, session);
    await session.join(name: 'Ada', goal: 'Travel', minutes: 10);
    await tester.pumpAndSettle();
    await go(tester, Area.speak);
    await press(tester, 'Add the key');
    Future<void> paste(String key) async {
      await tester.enterText(find.byType(TextField).first, key);
      await tester.ensureVisible(find.text('Save and test').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save and test').first);
      await tester.pumpAndSettle();
    }

    await paste('good');
    expect(find.textContaining('did not answer'), findsOneWidget);
    online = true;
    await paste('good');
    expect(find.text('The key works and is saved.'), findsOneWidget);
    expect(keys.keys, {'groq': 'good'});
    expect(session.can.mara, isTrue);
    await paste('bad');
    expect(find.textContaining('did not accept this key'), findsOneWidget);
    expect(keys.keys, {'groq': 'good'});
  });

  test('a device without the voice still opens', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    expect(
      const MethodChannel('aditok/files').invokeMethod<String>('voice'),
      throwsA(isA<MissingPluginException>()),
    );
  });
}
