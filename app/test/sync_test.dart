import 'dart:convert';
import 'dart:io';

import 'package:aditok/api.dart';
import 'package:aditok/engine/course.dart';
import 'package:aditok/engine/engine.dart';
import 'package:aditok/engine/store.dart';
import 'package:aditok/engine/sync.dart';
import 'package:aditok/main.dart';
import 'package:aditok/screens/nav.dart';
import 'package:aditok/session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart' show Size, TextField;

import 'courses_test.dart' as courses show find;
import 'courses_test.dart' show shelf;
import 'engine_test.dart' show MemoryKeys, readCourseFile;
import 'support.dart';

/// Set SYNC_TEST_URL to try the same against the real database functions. backend/sync has them.
final _real = Platform.environment['SYNC_TEST_URL'];

/// Does what backend/sync/0001_sync.sql does, as far as one learner's devices need it.
class MeetingPlace {
  final _accounts = <Map<String, Map<String, dynamic>>>[];
  final _devices = <String, int>{}, _codes = <String, int>{};
  bool reachable = true, turnsFail = false;
  int turns = 0;

  /// What answers for the language exchange, in the tests that need it.
  Json Function(String what, int account, Json body)? exchange;

  Future<http.Response> answer(http.Request request) async {
    if (!reachable) throw http.ClientException('offline');
    final Json body = jsonDecode(request.body);
    final what = request.url.pathSegments.last;
    if (turnsFail && what == 'sync_turn') return http.Response('', 503);
    final reply = _answer(what, body);
    return http.Response.bytes(utf8.encode(jsonEncode(reply)), 200);
  }

  Json _enter(int account) {
    final token = 'token-${_devices.length}';
    _devices[token] = account;
    return {'token': token};
  }

  /// Who shows themselves under which name, and who asked whom, with the answer.
  final _scores = <int, int>{}; // of those without sync
  final _names = <int, String>{}, _asked = <(int, int), bool>{};

  Json _friends(String what, int me, Json body) {
    switch (what) {
      case 'friends_on':
        _names[me] = body['name'];
      case 'friends_off':
        _names.remove(me);
        _asked.removeWhere((who, _) => who.$1 == me || who.$2 == me);
      case 'friend_add':
        final other = int.tryParse('${body['code']}'.replaceFirst('FRIENDS', ''));
        if (!_names.containsKey(other)) return {'error': 'wrong_code'};
        _asked[(me, other!)] = false;
      case 'friend_answer':
        final other = (body['id'] as int, me);
        body['yes'] ? _asked[other] = true : _asked.remove(other);
    }
    if (what == 'friends_score') _scores[me] = body['points'];
    int week(int account) =>
        _scores[account] ??
        _accounts[account].values
            .where((e) => e['kind'] == 'log')
            .fold(0, (sum, e) => sum + (e['data']['xp'] as int));
    return {
      'name': _names[me] ?? '?',
      'code': _names.containsKey(me) ? 'FRIENDS$me' : null,
      'week': week(me),
      'friends': [
        for (final MapEntry(key: (asker, asked), value: yes) in _asked.entries)
          if (asker == me || asked == me)
            () {
              final other = asker == me ? asked : asker;
              return {
                'id': other,
                'name': _names[other],
                'state': yes
                    ? 'friend'
                    : asker == me
                    ? 'asked'
                    : 'asks',
                'week': yes ? week(other) : null,
              };
            }(),
      ],
    };
  }

  Json _answer(String what, Json body) {
    if (what == 'sync_start') {
      _accounts.add({});
      _codes['RECOVERY'] = _accounts.length - 1;
      return {..._enter(_accounts.length - 1), 'recovery': 'RECOVERY'};
    }
    if (what == 'sync_join') {
      final account = _codes[body['code']];
      return account == null ? {'error': 'wrong_code'} : _enter(account);
    }
    final account = _devices[body['token']];
    if (account == null) return {'error': 'sync_unknown'};
    switch (what) {
      case 'sync_invite':
        _codes['INVITED'] = account;
        return {'code': 'INVITED', 'minutes': 10};
      case 'sync_recovery':
        return {'recovery': 'RECOVERY'};
      case 'sync_leave':
        _devices.removeWhere((t, a) => t == body['token'] || body['everything'] && a == account);
        return {};
    }
    if (what == 'sync_replace') return {};
    if (what == 'exchange' && exchange == null) {
      final friends = _names.containsKey(account);
      return {'stopped': false, 'friends': friends, 'me': null, 'chats': const <Object>[]};
    }
    if (what.startsWith('exchange')) return exchange!(what, account, body);
    if (what.startsWith('friend')) return _friends(what, account, body);
    turns++;
    final entries = _accounts[account];
    int last() => entries.values.fold(0, (n, e) => e['seq'] > n ? e['seq'] as int : n);
    final before = last();
    final int seen = body['seen'];
    var number = before;
    for (final Json entry in body['entries']) {
      final name = '${entry['kind']} ${entry['key']}', old = entries[name];
      number++;
      if (old != null &&
          old['seq'] > seen &&
          DateTime.parse(entry['at']).isBefore(DateTime.parse(old['at']))) {
        continue;
      }
      entries[name] = {...entry, 'seq': number};
    }
    final news = [
      for (final e in entries.values)
        if (e['seq'] > seen && e['seq'] <= before) e,
    ]..sort((a, b) => a['seq'] - b['seq']);
    return {
      'entries': news.take(300).toList(),
      'more': news.length > 300,
      'seen': news.length > 300 ? news[299]['seq'] : last(),
      'devices': _devices.values.where((a) => a == account).length,
    };
  }
}

/// One device with its own record and its own clock.
class Device {
  Device(MeetingPlace place, {this.ahead = Duration.zero}) {
    final real = _real;
    engine = Engine(
      store: store,
      shelf: shelf,
      read: readCourseFile,
      http: real == null ? MockClient(place.answer) : http.Client(),
      keys: MemoryKeys(),
      meeting: Meeting(real ?? 'http://sync', 'public'),
    );
    session = phoneSession(engine);
  }

  Duration ahead;
  late final store = Store('', clock: () => DateTime.now().add(ahead));
  late final Engine engine;
  late final Session session;

  Future<void> begin(String name, {String study = 'es'}) async {
    await session.start();
    final all = await session.studies();
    await session.join(
      name: name,
      goal: 'Work',
      minutes: 20,
      study: all.firstWhere((s) => s.code == study),
      level: 'A1',
    );
  }

  /// Answers every exercise of the next lesson, as right as the course has it.
  Future<void> learn({bool wrong = false}) async {
    final home = await session.home();
    final lesson = await session.lesson(home.next!.id);
    final course = await Course.open(courses.find('es').file, readCourseFile);
    for (final x in lesson.exercises) {
      final right = (course.byVersion[x.versionId]!.body['answer'] as List).cast<String>();
      await session.submit(
        attemptId: Store.newId(),
        exercise: x,
        answer: wrong ? ['nothing'] : right,
        helped: false,
        took: const Duration(seconds: 4),
        at: store.now,
      );
    }
  }

  /// The database does not keep the order of names.
  static Object? _ordered(Object? value) => switch (value) {
    Json() => {for (final k in value.keys.toList()..sort()) k: _ordered(value[k])},
    _ => value,
  };

  /// What the devices are to agree on.
  Json get shared => {
    for (final (name, sql) in [
      ('me', 'select display_name, streaks_on, corrections from profile, preference'),
      ('courses', 'select course_id, goal, daily_minutes, start, variety from enrolment'),
      ('attempts', 'select id, activity_id, answer, outcome, occurred_at from attempt'),
      ('states', 'select item_id, mastery, confidence, status, last_seen_at from item_state'),
      ('log', 'select sid, kind, xp, seconds, local_date from practice_log'),
      (
        'cards',
        'select target, meaning, stability, misses, due_at, reviewed_at, memory, item_id from card',
      ),
      ('made', 'select id, kind, data from made'),
    ])
      name: [for (final r in store.rows('$sql order by 1, 2')) '${_ordered(r)}'],
  };
}

void main() {
  late MeetingPlace place;
  setUpAll(() async {
    await loadFonts();
    // Flutter's tests answer every request with 400 themselves.
    if (_real != null) HttpOverrides.global = null;
  });
  setUp(() => place = MeetingPlace());

  Future<(Device, Device)> pair({bool usedBefore = false}) async {
    final phone = Device(place), pc = Device(place);
    await phone.begin('Ada');
    await phone.learn();
    await phone.session.saveWord('la llave', 'key', 'own');
    await phone.session.startSync();
    if (usedBefore) {
      await pc.begin('Somebody');
      await pc.learn(wrong: true);
      await pc.session.saveWord('el zumo', 'juice', 'own');
    } else {
      await pc.session.start();
      expect(pc.session.stage, Stage.signedOut);
    }
    await pc.session.joinSync(await phone.session.inviteDevice());
    return (phone, pc);
  }

  test('a new device gets everything', () async {
    final (phone, pc) = await pair();
    expect(pc.session.stage, Stage.ready);
    expect((pc.session.name, pc.session.study.code), ('Ada', 'es'));
    expect(pc.shared, phone.shared);
    expect((pc.shared['attempts'] as List).length, greaterThan(5));
    expect((await pc.session.home()).next!.id, (await phone.session.home()).next!.id);
    expect((await pc.session.together())['devices'], 2);
  });

  test('both go on, and both know it', () async {
    final (phone, pc) = await pair();
    var told = 0;
    phone.engine.sync.addListener(() => told++);
    await pc.learn();
    await pc.session.change({'streaks_on': false});
    final word = (await pc.session.words()).firstWhere((w) => w.target == 'la llave');
    await pc.session.removeWord(word.id);
    await phone.learn(wrong: true);
    await phone.session.review((await phone.session.wordsDue()).first.id, 'good');
    for (final device in [pc, phone, pc]) {
      await device.session.syncNow();
    }
    expect(pc.shared, phone.shared);
    expect(told, 1);
    expect(phone.session.preferences.streaks, isFalse);
    expect((await phone.session.words()).map((w) => w.target), isNot(contains('la llave')));
    expect((await phone.session.together())['waiting'], 0);
    // Nothing is sent back and forth for ever.
    final turns = place.turns;
    await pc.session.syncNow();
    await phone.session.syncNow();
    if (_real == null) expect(place.turns, turns + 2);
  });

  test('two records become one', () async {
    final (phone, pc) = await pair(usedBefore: true);
    await phone.session.syncNow();
    expect(pc.shared, phone.shared);
    expect(pc.session.name, 'Ada');
    expect(
      (await phone.session.words()).map((w) => w.target),
      containsAll(['la llave', 'el zumo']),
    );
  });

  test('the later review of a word stays', () async {
    final (phone, pc) = await pair();
    Future<void> review(Device on, String answer) async {
      final word = (await on.session.words()).firstWhere((w) => w.target == 'la llave');
      await on.session.review(word.id, answer);
    }

    await review(pc, 'easy');
    await review(phone, 'again');
    await phone.session.syncNow();
    await pc.session.syncNow();
    await phone.session.syncNow();
    expect(pc.shared, phone.shared);
    final card = pc.store.row("select misses from card where target = 'la llave'")!;
    expect(card['misses'], 1);
  });

  test('without internet the record goes on', () async {
    if (_real != null) return;
    final (phone, pc) = await pair();
    place.reachable = false;
    await phone.learn();
    await expectLater(phone.session.syncNow(), throwsA(isA<ApiException>()));
    final before = await phone.session.together();
    expect((before['problem'], before['waiting'] > 5), ('no_internet', true));
    place.reachable = true;
    expect((await phone.session.syncNow())['problem'], isNull);
    await pc.session.syncNow();
    expect(pc.shared, phone.shared);
  });

  test('a wrong code changes nothing', () async {
    final device = Device(place);
    await device.session.start();
    await expectLater(
      device.session.joinSync('WRONG'),
      throwsA(isA<ApiException>().having((e) => e.code, 'code', 'wrong_code')),
    );
    expect(device.engine.hasLearner, isFalse);
    expect(device.engine.sync.status['on'], isFalse);
  });

  test('a new device that gets nothing stays new', () async {
    if (_real != null) return;
    final phone = Device(place), pc = Device(place);
    await phone.begin('Ada');
    place.turnsFail = true;
    // The recovery code comes although the first exchange failed.
    expect(await phone.session.startSync(), 'RECOVERY');
    await pc.session.start();
    await expectLater(pc.session.joinSync('RECOVERY'), throwsA(isA<ApiException>()));
    expect((pc.engine.hasLearner, pc.engine.sync.on), (false, false));
    place.turnsFail = false;
    await phone.session.syncNow();
    await pc.session.joinSync('RECOVERY');
    expect(pc.shared, phone.shared);
  });

  test('leaving', () async {
    final (phone, pc) = await pair();
    final all = pc.shared;
    await pc.session.leaveSync();
    expect(pc.shared, all, reason: 'the record stays');
    await phone.session.syncNow();
    expect((await phone.session.together())['devices'], 1);
    // It can come back, and what it did meanwhile comes along.
    await pc.learn();
    await pc.session.joinSync(await phone.session.inviteDevice());
    await phone.session.syncNow();
    expect(pc.shared, phone.shared);
    // Deleting everything on one device removes the account. The other keeps its own record.
    await pc.session.deleteAccount();
    expect(pc.engine.hasLearner, isFalse);
    await expectLater(
      phone.session.syncNow(),
      throwsA(isA<ApiException>().having((e) => e.code, 'code', 'sync_unknown')),
    );
    expect((await phone.session.together())['on'], isFalse);
    expect((await phone.session.home()).next, isNotNull);
  });

  /// Set SHOTS to a folder to look at the pages.
  Future<void> look(WidgetTester tester, String name) async {
    final folder = Platform.environment['SHOTS'];
    if (folder == null) return;
    await expectLater(find.byType(AditokApp), matchesGoldenFile('$folder/$name.png'));
  }

  for (final (size, scale) in [(const Size(390, 844), 1.0), (const Size(320, 640), 1.6)]) {
    testWidgets('the pages for sync and friends, ${size.width.round()} wide', (tester) async {
      if (_real != null) return;
      final phone = Device(place), pc = Device(place);
      await phone.begin('Ada');
      await phone.learn();
      await openApp(tester, phone.session, size: size, textScale: scale);
      await go(tester, Area.profile);
      await press(tester, 'Phone and computer');
      await look(tester, 'sync-off-${size.width}');
      place.reachable = false;
      await press(tester, 'Start sync');
      expect(find.textContaining('Check your internet').hitTestable(), findsOneWidget);
      place.reachable = true;
      await press(tester, 'Start sync');
      expect(find.text('Write this down').hitTestable(), findsOneWidget);
      await look(tester, 'recovery-${size.width}');
      await press(tester, 'I have written it down');
      expect(find.text('Write this down'), findsNothing);
      await press(tester, 'New recovery code');
      expect(find.text('Write this down').hitTestable(), findsOneWidget);
      await press(tester, 'I have written it down');
      await press(tester, 'Add a device');
      expect(find.text('INVI TED').hitTestable(), findsOneWidget);
      await look(tester, 'sync-on-${size.width}');
      await back(tester);

      await press(tester, 'Friends');
      await look(tester, 'friends-off-${size.width}');
      await press(tester, 'Turn on friends');
      expect(find.text('Ada (you)'), findsOneWidget);
      // Ben is another learner, who asks from his own device.
      await pc.begin('Ben');
      await pc.session.showToFriends('Ben');
      await pc.session.addFriend('FRIENDS0');
      await back(tester);
      await press(tester, 'Friends');
      expect(find.text('Ben wants to be your friend.'), findsOneWidget);
      await look(tester, 'asked-${size.width}');
      await press(tester, 'Yes');
      expect(find.text('0 points'), findsOneWidget);
      expect(find.text('70 points'), findsOneWidget);
      await look(tester, 'ranking-${size.width}');
      await tester.enterText(find.byType(TextField), 'nobody');
      await press(tester, 'Ask');
      expect(find.textContaining('This code does not work').hitTestable(), findsOneWidget);
      await press(tester, 'Remove Ben');
      expect(find.text('0 points'), findsNothing);
      await press(tester, 'Turn off friends');
      expect(find.text('Turn on friends'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });

    testWidgets('a new device joins on its first page, ${size.width.round()} wide', (tester) async {
      if (_real != null) return;
      final phone = Device(place), pc = Device(place);
      await phone.begin('Ada');
      await phone.session.startSync();
      await openApp(tester, pc.session, size: size, textScale: scale);
      await look(tester, 'welcome-${size.width}');
      await press(tester, 'I already use Aditok');
      await tester.enterText(find.byType(TextField), 'WRONG');
      await press(tester, 'Bring my progress here');
      expect(find.textContaining('This code does not work'), findsOneWidget);
      await look(tester, 'join-${size.width}');
      await tester.enterText(find.byType(TextField), 'RECOVERY');
      await press(tester, 'Bring my progress here');
      expect(find.byType(AreaPage), findsOneWidget);
      expect(pc.session.name, 'Ada');
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });
  }

  test('friends see the points of somebody without sync', () async {
    final ada = Device(place), ben = Device(place);
    await ada.begin('Ada');
    await ben.begin('Ben');
    await ada.learn();
    final code = (await ada.session.showToFriends('Ada')).code!;
    await ben.session.showToFriends('Ben');
    final asked = await ben.session.addFriend(code);
    expect(asked.all.single.state, 'asked');
    await ada.session.answerFriend((await ada.session.friends()).all.single.id, yes: true);
    final points = (await ben.session.friends()).all.single.week!;
    expect(points, greaterThan(0));
    expect((await ada.session.friends()).week, points);
    // What Ada does next reaches Ben although she does not open the page.
    await ada.learn();
    await ada.session.exchange();
    expect((await ben.session.friends()).all.single.week, greaterThan(points));
    expect((await ada.session.together())['on'], isFalse);
    await ada.session.leaveFriends();
    expect((await ada.session.together())['member'], isFalse);
    expect((await ben.session.friends()).all, isEmpty);
  });

  test('a backup ends sync on this device', () async {
    final (phone, pc) = await pair();
    final file = await phone.session.backup();
    await phone.learn();
    await phone.session.restore(file);
    expect((await phone.session.together())['on'], isFalse);
    expect(phone.shared['attempts'], pc.shared['attempts']);
  });
}
