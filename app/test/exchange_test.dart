import 'dart:convert';
import 'dart:io';

import 'package:aditok/api.dart';
import 'package:aditok/engine/store.dart';
import 'package:aditok/main.dart';
import 'package:aditok/screens/nav.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Size, TextField;

import 'support.dart';
import 'sync_test.dart' show Device, MeetingPlace;

final _real = Platform.environment['SYNC_TEST_URL'];

/// Does what backend/sync/0002_exchange.sql does, as far as the pages need it. The rules
/// themselves are tested there, and here too when SYNC_TEST_URL is set.
class ExchangePlace {
  final people = <int, Json>{};
  final asked = <(int, int), bool>{};
  final messages = <(int, String, String)>[]; // sender, key, text
  final reports = <Json>[];
  final _parted = <(int, int)>{};

  bool _together(int a, int b) => (asked[(a, b)] ?? asked[(b, a)]) ?? false;
  bool _new(int a, int b) =>
      ![(a, b), (b, a)].any((x) => asked.containsKey(x) || _parted.contains(x));

  Json answer(String what, int me, Json body) {
    final int other = body['id'] ?? -1;
    switch (what) {
      case 'exchange_on':
        if (body['adult'] != true) return {'error': 'adults_only'};
        people[me] = {...body..remove('token'), 'id': me};
      case 'exchange_off':
        people.remove(me);
        asked.removeWhere((k, _) => k.$1 == me || k.$2 == me);
      case 'exchange_find':
        return {
          'people': [
            for (final MapEntry(key: id, value: p) in people.entries)
              if (id != me && _new(id, me) && (p['speaks'] as List).contains(people[me]!['learns']))
                p,
          ],
        };
      case 'exchange_ask':
        asked[(me, other)] = false;
      case 'exchange_answer' || 'exchange_report':
        if (what == 'exchange_report') reports.add(body);
        if (body['yes'] == true) {
          asked[(other, me)] = true;
        } else {
          _parted.add((me, other));
          asked
            ..remove((me, other))
            ..remove((other, me));
        }
      case 'exchange_read':
        if (!_together(me, other)) return {'error': 'partner_gone'};
        return {
          'messages': [
            for (final (n, m) in messages.indexed)
              if (n + 1 > body['after'])
                {'id': n + 1, 'mine': m.$1 == me, 'text': m.$3, 'at': '2026-12-29T18:0$n:00Z'},
          ],
        };
      case 'exchange_send':
        if (!_together(me, other)) return {'error': 'partner_gone'};
        if (!messages.any((m) => m.$2 == body['key'])) {
          messages.add((me, body['key'], body['body']));
        }
        return {};
    }
    return {
      'stopped': false,
      'me': people[me],
      'chats': [
        for (final MapEntry(key: (a, b), value: yes) in asked.entries)
          if (a == me || b == me)
            {
              ...people[a == me ? b : a]!,
              'state': yes
                  ? 'partner'
                  : a == me
                  ? 'asked'
                  : 'asks',
              'last': messages.lastOrNull?.$3,
              'last_mine': messages.lastOrNull?.$1 == me,
              'unread': messages.where((m) => m.$1 != me).length,
            },
      ],
    };
  }
}

void main() {
  late MeetingPlace place;
  late ExchangePlace exchange;
  setUpAll(() async {
    await loadFonts();
    if (_real != null) HttpOverrides.global = null;
  });
  setUp(() {
    exchange = ExchangePlace();
    place = MeetingPlace()..exchange = exchange.answer;
  });

  /// Somebody who learns Spanish and speaks [speaks].
  Future<Device> learner(String name, List<String> speaks, {String learns = 'es'}) async {
    final device = Device(place);
    await device.begin(name, study: learns);
    await device.session.startSync();
    await device.session.joinExchange(name: name, speaks: speaks, topics: ['food'], adult: true);
    return device;
  }

  test('two learners meet, write and part', () async {
    // Each learns what the other speaks. The names are new, because a real place remembers.
    final ada = await learner('Ada', ['en'], learns: 'es');
    final eva = await learner('Eva', ['es'], learns: 'en');
    final found = await ada.session.findPeople();
    final id = found.first.id;
    expect((found.first.name, found.first.learns), ('Eva', 'en'));
    expect((await ada.session.askPerson(id)).chats.first.state, 'asked');
    final asks = (await eva.session.exchange()).chats.single;
    expect((asks.person.name, asks.state), ('Ada', 'asks'));
    await expectLater(
      ada.session.sendMessage(id, key: Store.newId(), text: 'Hola'),
      throwsA(isA<ApiException>().having((e) => e.code, 'code', 'partner_gone')),
    );
    await eva.session.answerPerson(asks.person.id, yes: true);
    final key = Store.newId();
    for (var n = 0; n < 2; n++) {
      await ada.session.sendMessage(id, key: key, text: '¡Hola! 👋');
    }
    final got = await eva.session.messages(asks.person.id, after: 0);
    expect([for (final m in got) (m.mine, m.text)], [(false, '¡Hola! 👋')]);
    expect(await eva.session.messages(asks.person.id, after: got.last.id), isEmpty);
    await eva.session.reportPerson(asks.person.id, reason: 'other', note: '');
    expect((await ada.session.exchange()).chats, isEmpty);
    await ada.session.leaveExchange();
    expect((await ada.session.exchange()).me, isNull);
  });

  /// Set SHOTS to a folder to look at the pages.
  Future<void> look(WidgetTester tester, String name) async {
    final folder = Platform.environment['SHOTS'];
    if (folder == null) return;
    await expectLater(find.byType(AditokApp), matchesGoldenFile('$folder/$name.png'));
  }

  for (final (size, scale) in [(const Size(390, 844), 1.0), (const Size(320, 640), 1.6)]) {
    final wide = size.width.round();
    testWidgets('the pages of the exchange, $wide wide', (tester) async {
      if (_real != null) return;
      final phone = Device(place);
      await phone.begin('Ada');
      await openApp(tester, phone.session, size: size, textScale: scale);
      await go(tester, Area.profile);
      await press(tester, 'Language exchange');
      expect(find.text('Turn on sync'), findsOneWidget);
      await phone.session.startSync();
      await back(tester);
      await press(tester, 'Language exchange');
      await look(tester, 'exchange-off-$wide');
      await press(tester, 'Music');
      await look(tester, 'exchange-form-$wide');
      await press(tester, 'Join the exchange');
      expect(find.textContaining('only for adults').hitTestable(), findsOneWidget);
      await press(tester, 'I am 18 or older');
      await press(tester, 'Join the exchange');
      expect(find.textContaining('Nobody new speaks Spanish'), findsOneWidget);
      expect(exchange.people.values.single, containsPair('speaks', ['en']));

      final eva = await learner('Eva', ['es', 'de'], learns: 'en');
      final leo = await learner('Leo', ['es'], learns: 'en');
      await leo.session.askPerson(0);
      await back(tester);
      await press(tester, 'Language exchange');
      expect(find.text('Leo would like to write with you.'), findsOneWidget);
      await look(tester, 'exchange-people-$wide');
      await press(tester, 'No, thank you');
      expect(find.textContaining('would like to write'), findsNothing);
      await press(tester, 'Ask Eva');
      expect(find.textContaining('as soon as Eva says yes').hitTestable(), findsOneWidget);
      await eva.session.answerPerson(0, yes: true);
      await eva.session.sendMessage(0, key: 'a', text: '¡Hola, Ada! ¿Qué tal?');
      await back(tester);
      await press(tester, 'Language exchange');
      expect(find.text('1 new'), findsOneWidget);
      await look(tester, 'exchange-chats-$wide');

      await press(tester, 'Eva');
      expect(find.text('¡Hola, Ada! ¿Qué tal?'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Muy bien, gracias. ¿Y tú?');
      place.reachable = false;
      await tester.tap(find.bySemanticsLabel('Send'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Check your internet'), findsOneWidget);
      expect(exchange.messages, hasLength(1));
      place.reachable = true;
      await tester.tap(find.bySemanticsLabel('Send'));
      await tester.pumpAndSettle();
      expect(exchange.messages.last.$3, 'Muy bien, gracias. ¿Y tú?');
      expect(find.text('Muy bien, gracias. ¿Y tú?'), findsOneWidget);
      // What the other writes appears by itself.
      await eva.session.sendMessage(0, key: 'b', text: 'What do you like to cook?');
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(find.text('What do you like to cook?'), findsOneWidget);
      await look(tester, 'exchange-chat-$wide');

      await tester.tap(find.bySemanticsLabel('Block or report'));
      await tester.pumpAndSettle();
      await look(tester, 'exchange-safety-$wide');
      await press(tester, 'Report and block');
      expect(find.text('Choose a reason first.').hitTestable(), findsOneWidget);
      await press(tester, 'Asks for money or data');
      await press(tester, 'Report and block');
      expect(jsonEncode(exchange.reports.single), contains('"reason":"money"'));
      expect(find.text('Eva'), findsNothing);
      await press(tester, 'Leave the exchange');
      await press(tester, 'Leave the exchange');
      expect(find.text('Join the exchange'), findsOneWidget);
      expect(exchange.people.keys, isNot(contains(0)));
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });
  }
}
