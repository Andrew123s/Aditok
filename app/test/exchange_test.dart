import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:aditok/api.dart';
import 'package:aditok/engine/adpcm.dart';
import 'package:aditok/engine/store.dart';
import 'package:aditok/main.dart';
import 'package:aditok/screens/nav.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show AppLifecycleState, Size, TextField;

import 'support.dart';
import 'sync_test.dart' show Device, MeetingPlace;

final _real = Platform.environment['SYNC_TEST_URL'];

/// Does what the exchange in backend/sync does, as far as the pages need it. The rules
/// themselves are tested there, and here too when SYNC_TEST_URL is set.
class ExchangePlace {
  final people = <int, Json>{};
  final asked = <(int, int), bool>{};
  final messages = <(int, String, String)>[]; // sender, key, text
  final sounds = <int, (int, String)>{}; // by message: milliseconds, recording
  final reports = <Json>[];
  final codes = <String, int>{}; // and who made them
  ({int caller, bool video, bool answered})? call;
  final _parted = <(int, int)>{};

  bool _together(int a, int b) => (asked[(a, b)] ?? asked[(b, a)]) ?? false;
  bool _new(int a, int b) =>
      ![(a, b), (b, a)].any((x) => asked.containsKey(x) || _parted.contains(x));

  /// Whether somebody speaks a language, or one that somebody else learns.
  static bool _speaks(Json person, Object wanted) =>
      [if (wanted is Json) ...(wanted['goals'] as Map).keys else wanted]
          .any((person['speaks'] as List).contains);

  Json answer(String what, int me, Json body) {
    final int other = body['id'] ?? -1;
    switch (what) {
      case 'exchange_join':
        if (body['adult'] != true) return {'error': 'adults_only'};
        people[me] = {...body..remove('token'), 'id': me};
      case 'exchange_off':
        people.remove(me);
        asked.removeWhere((k, _) => k.$1 == me || k.$2 == me);
      case 'exchange_find':
        return {
          'people': [
            for (final MapEntry(key: id, value: p) in people.entries)
              if (id != me && _new(id, me) && _speaks(p, body['language'] ?? people[me]!))
                {...p, 'mutual': _speaks(people[me]!, p)},
          ]..sort((a, b) => a['mutual'] == b['mutual'] ? 0 : (a['mutual'] as bool ? -1 : 1)),
        };
      case 'exchange_invites':
        if (body['make'] == true) codes['CODE000${codes.length + 2}'] = me;
        codes.remove(body['cancel']);
        return {
          'invites': [
            for (final MapEntry(key: code, value: owner) in codes.entries)
              if (owner == me) {'code': code, 'until': '2027-01-05T18:00:00Z'},
          ],
        };
      case 'exchange_enter':
        final from = codes[body['code']];
        if (from == null) return {'error': 'wrong_code'};
        if (from == me) return {'error': 'own_code'};
        codes.remove(body['code']);
        asked.remove((me, from));
        asked[(from, me)] = true;
        return {...answer('exchange', me, {}), 'met': from};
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
          'calls': true,
          'call': call == null
              ? null
              : {'mine': call!.caller == me, 'video': call!.video, 'answered': call!.answered},
          'messages': [
            for (final (n, m) in messages.indexed)
              if (n + 1 > body['after'])
                {
                  'id': n + 1,
                  'mine': m.$1 == me,
                  'text': m.$3,
                  'at': '2026-12-29T18:0$n:00Z',
                  'ms': sounds[n + 1]?.$1,
                },
          ],
        };
      case 'exchange_call':
        if (call == null && body['answer'] == true) return {'error': 'call_over'};
        if (call == null) messages.add((me, 'call${messages.length}', 'Video call'));
        call = (
          caller: call?.caller ?? me,
          video: call?.video ?? body['video'],
          answered: call != null && call!.caller != me,
        );
        return {'url': 'wss://x', 'ticket': 'for$me'};
      case 'exchange_hang_up':
        call = null;
        return {};
      case 'exchange_say':
        if (!messages.any((m) => m.$2 == body['key'])) {
          messages.add((me, body['key'], 'Voice message'));
          sounds[messages.length] = (body['ms'], body['sound']);
        }
        return {};
      case 'exchange_hear':
        final sound = sounds[body['message']]?.$2;
        return sound == null ? {'error': 'recording_gone'} : {'sound': sound};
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

/// What the microphone gives: a tone with 16 bits a sample, 16,000 samples a second.
Uint8List tone(double seconds, {int rate = 16000}) {
  final count = (seconds * rate).round();
  final wav = Uint8List(44 + count * 2), file = ByteData.sublistView(wav);
  wav
    ..setAll(0, ascii.encode('RIFF'))
    ..setAll(8, ascii.encode('WAVEfmt '))
    ..setAll(36, ascii.encode('data'));
  file
    ..setUint32(4, wav.length - 8, Endian.little)
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 1, Endian.little)
    ..setUint16(22, 1, Endian.little)
    ..setUint32(24, rate, Endian.little)
    ..setUint32(28, rate * 2, Endian.little)
    ..setUint16(32, 2, Endian.little)
    ..setUint16(34, 16, Endian.little)
    ..setUint32(40, count * 2, Endian.little);
  for (var n = 0; n < count; n++) {
    file.setInt16(44 + n * 2, (12000 * sin(2 * pi * 440 * n / rate)).round(), Endian.little);
  }
  return wav;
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
    await device.session.joinExchange(
      name: name,
      speaks: speaks,
      goals: {learns: 'A1'},
      topics: ['food'],
      adult: true,
    );
    return device;
  }

  test('two learners meet, write and part', () async {
    // Each learns what the other speaks. The names are new, because a real place remembers.
    final ada = await learner('Ada', ['en'], learns: 'es');
    final eva = await learner('Eva', ['es'], learns: 'en');
    final found = await ada.session.findPeople();
    final id = found.first.id;
    expect((found.first.name, found.first.goals['en'], found.first.mutual), ('Eva', 'A1', true));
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
    final got = (await eva.session.chat(asks.person.id, after: 0)).messages;
    expect([for (final m in got) (m.mine, m.text)], [(false, '¡Hola! 👋')]);
    expect((await eva.session.chat(asks.person.id, after: got.last.id)).messages, isEmpty);
    final sound = pack(tone(2))!, spoken = Store.newId();
    for (var n = 0; n < 2; n++) {
      await ada.session.sendRecording(
        id,
        key: spoken,
        sound: sound,
        length: const Duration(seconds: 2),
      );
    }
    final said = ((await eva.session.chat(asks.person.id, after: got.last.id)).messages).single;
    expect((said.mine, said.spoken), (false, const Duration(seconds: 2)));
    expect(await eva.session.recording(asks.person.id, said.id), sound);
    await expectLater(
      eva.session.recording(asks.person.id, said.id + 1000000),
      throwsA(isA<ApiException>().having((e) => e.code, 'code', 'recording_gone')),
    );
    // Calls need the key of LiveKit, which a test does not have.
    if (_real == null) {
      final eva1 = asks.person.id;
      expect((await ada.session.call(id, video: true, answer: false)).url, 'wss://x');
      final ring = (await eva.session.callWith(eva1))!;
      expect((ring.mine, ring.video, ring.answered), (false, true, false));
      await eva.session.call(eva1, video: false, answer: true);
      expect((await ada.session.callWith(id))!.answered, isTrue);
      await eva.session.hangUp(eva1);
      expect(await ada.session.callWith(id), isNull);
    } else {
      expect((await ada.session.chat(id, after: 0)).calls, isFalse);
      await expectLater(
        ada.session.call(id, video: true, answer: false),
        throwsA(isA<ApiException>().having((e) => e.code, 'code', 'calls_off')),
      );
      await ada.session.hangUp(id);
    }
    await eva.session.reportPerson(asks.person.id, reason: 'other', note: '');
    expect((await ada.session.exchange()).chats, isEmpty);
    await ada.session.leaveExchange();
    expect((await ada.session.exchange()).me, isNull);
  });

  test('a code brings two friends together, whatever they learn', () async {
    final ada = await learner('Ada', ['en'], learns: 'es');
    final ben = await learner('Ben', ['en'], learns: 'fr');
    final made = (await ada.session.invites(make: true)).single;
    expect(made.link, endsWith('/friend/#${made.code}'));
    await expectLater(
      ada.session.enterCode(made.code),
      throwsA(isA<ApiException>().having((e) => e.code, 'code', 'own_code')),
    );
    ben.session.openLink(Uri.parse('aditok://friend/${made.code}'));
    expect(ben.session.friendCode, made.code);
    final chat = await ben.session.enterCode(ben.session.friendCode!);
    expect((chat.person.name, chat.state, ben.session.friendCode), ('Ada', 'partner', null));
    await ben.session.sendMessage(chat.person.id, key: Store.newId(), text: 'Hi');
    final there = (await ada.session.exchange()).chats.single;
    expect((there.person.name, there.unread, ada.session.waiting.value), ('Ben', 1, 1));
    expect(await ada.session.invites(), isEmpty);
    await expectLater(
      ben.session.enterCode(made.code),
      throwsA(isA<ApiException>().having((e) => e.code, 'code', 'wrong_code')),
    );
    final second = (await ada.session.invites(make: true)).single.code;
    expect(await ada.session.invites(cancel: second), isEmpty);
    for (final wrong in ['aditok://friend/', 'aditok://friend/a%20b', 'aditok://other/ABCD2345']) {
      ben.session.openLink(Uri.parse(wrong));
    }
    expect(ben.session.friendCode, isNull);
  });

  test('the exchange needs no sync, and stays when sync comes and goes', () async {
    final ada = await learner('Ada', ['en'], learns: 'es');
    expect((await ada.session.together())['on'], isFalse);
    final me = (await ada.session.exchange()).me!.id;
    await ada.session.startSync();
    expect((await ada.session.exchange()).me!.id, me);
    await ada.session.leaveSync();
    expect((await ada.session.together())['on'], isFalse);
    expect((await ada.session.exchange()).me!.id, me);
    // Whoever leaves the exchange as well leaves nothing behind.
    await ada.session.leaveExchange();
    expect((await ada.session.together())['member'], isFalse);
  });

  test('a recording gets small and sounds the same', () {
    final wav = tone(60), small = pack(wav)!, back = unpack(small)!;
    // The database takes up to 500,000 bytes.
    expect(small.length, lessThan(490000));
    final before = ByteData.sublistView(wav, 44), after = ByteData.sublistView(back, 44);
    var signal = 0.0, noise = 0.0;
    for (var at = 0; at < before.lengthInBytes; at += 2) {
      final a = before.getInt16(at, Endian.little), b = after.getInt16(at, Endian.little);
      signal += a * a;
      noise += (a - b) * (a - b);
    }
    expect(10 * log(signal / noise) / ln10, greaterThan(25));
    // Set SHOTS to a folder to let another program open it.
    if (Platform.environment['SHOTS'] case final folder?) {
      File('$folder/small.wav').writeAsBytesSync(small);
      File('$folder/back.wav').writeAsBytesSync(back);
    }
  });

  test('nothing else is taken for a recording', () {
    final small = pack(tone(1))!;
    for (final wrong in [Uint8List(0), Uint8List(44), Uint8List(4000), tone(1)]) {
      expect(unpack(wrong), isNull);
    }
    expect(pack(small), isNull);
    expect(pack(Uint8List(44)), isNull);
    // Cut off or broken anywhere, it may sound wrong, but it must not stop the app.
    final chance = Random(1);
    for (var n = 0; n < 2000; n++) {
      final broken = Uint8List.fromList(small.sublist(0, chance.nextInt(small.length)));
      for (var k = 0; k < 4 && broken.isNotEmpty; k++) {
        broken[chance.nextInt(min(broken.length, 80))] = chance.nextInt(256);
      }
      unpack(broken);
      pack(broken);
    }
  });

  /// Set SHOTS to a folder to look at the pages.
  Future<void> look(WidgetTester tester, String name) async {
    final folder = Platform.environment['SHOTS'];
    if (folder == null) return;
    await expectLater(find.byType(AditokApp), matchesGoldenFile('$folder/$name.png'));
  }

  testWidgets('somebody new opens a friend\'s link', (tester) async {
    if (_real != null) return;
    final mia = await learner('Mia', ['de'], learns: 'fr');
    final code = (await mia.session.invites(make: true)).single.code;
    final phone = Device(place);
    await phone.begin('Ada');
    phone.session.openLink(Uri.parse('aditok://friend/$code'));
    await openApp(tester, phone.session, size: const Size(390, 844));
    expect(find.text(code), findsOneWidget);
    await look(tester, 'new-link');
    await press(tester, 'I am 18 or older');
    await press(tester, 'Join the exchange');
    expect(find.bySemanticsLabel('Record a voice message'), findsOneWidget);
    expect(exchange.asked.values.single, isTrue);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  for (final (size, scale) in [(const Size(390, 844), 1.0), (const Size(320, 640), 1.6)]) {
    final wide = size.width.round();
    testWidgets('the pages of the exchange, $wide wide', (tester) async {
      if (_real != null) return;
      final phone = Device(place);
      await phone.begin('Ada');
      await openApp(tester, phone.session, size: size, textScale: scale);
      await tester.tap(find.text('Find'));
      await tester.pumpAndSettle();
      await look(tester, 'exchange-off-$wide');
      await press(tester, 'Music');
      await look(tester, 'exchange-form-$wide');
      await press(tester, 'Join the exchange');
      expect(find.textContaining('only for adults').hitTestable(), findsOneWidget);
      await press(tester, 'I am 18 or older');
      await press(tester, 'Join the exchange');
      expect(find.textContaining('nobody else in the exchange speaks Spanish'), findsOneWidget);
      expect(place.turns, 0, reason: 'sync stays off');
      expect(exchange.people.values.single, containsPair('speaks', ['en']));
      final me = exchange.people.keys.single;

      final eva = await learner('Eva', ['es', 'de'], learns: 'en');
      final leo = await learner('Leo', ['es'], learns: 'en');
      final mia = await learner('Mia', ['es'], learns: 'fr');
      await leo.session.askPerson(me);
      await go(tester, Area.find);
      expect(find.bySemanticsLabel(RegExp('1 new')), findsOneWidget);
      expect(find.text('Leo invites you to a language exchange.'), findsOneWidget);
      expect(find.text('You can help each other', skipOffstage: false), findsOneWidget);
      expect(find.text('They also speak Spanish', skipOffstage: false), findsOneWidget);
      expect(find.text('Invite Mia', skipOffstage: false), findsOneWidget);
      await look(tester, 'exchange-people-$wide');
      await press(tester, 'No, thank you');
      expect(find.textContaining('invites you'), findsNothing);
      expect(find.bySemanticsLabel(RegExp('1 new')), findsNothing);
      await press(tester, 'Invite Eva');
      expect(find.textContaining('as soon as Eva says yes').hitTestable(), findsOneWidget);
      await eva.session.answerPerson(me, yes: true);
      await eva.session.sendMessage(me, key: 'a', text: '¡Hola, Ada! ¿Qué tal?');
      await go(tester, Area.find);
      expect(find.text('1 new'), findsOneWidget);
      await look(tester, 'exchange-chats-$wide');

      await press(tester, 'Eva');
      expect(find.text('¡Hola, Ada! ¿Qué tal?'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Muy bien, gracias. ¿Y tú?');
      await tester.pump();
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
      await eva.session.sendMessage(me, key: 'b', text: 'What do you like to cook?');
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(find.text('What do you like to cook?'), findsOneWidget);
      await look(tester, 'exchange-chat-$wide');

      // A voice message: too long is stopped, a draft can be heard, thrown away or sent.
      final sounds = phone.session.sounds as FakeSounds;
      sounds.allowed = false;
      await tester.tap(find.bySemanticsLabel('Record a voice message'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Allow the microphone'), findsOneWidget);
      sounds
        ..allowed = true
        ..recorded = tone(3);
      await tester.tap(find.bySemanticsLabel('Record a voice message'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      expect(find.text('Recording 0:05 of 1:00'), findsOneWidget);
      await look(tester, 'exchange-recording-$wide');
      await tester.tap(find.bySemanticsLabel('Discard'));
      await tester.pumpAndSettle();
      expect((sounds.recording, exchange.sounds.length), (false, 0));
      await tester.tap(find.bySemanticsLabel('Record a voice message'));
      await tester.pump();
      for (var n = 0; n < 61; n++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(sounds.recording, isFalse);
      await tester.tap(find.bySemanticsLabel('Play, 0:03'));
      await tester.pumpAndSettle();
      expect(sounds.played, 1);
      await look(tester, 'exchange-draft-$wide');
      place.reachable = false;
      await tester.tap(find.bySemanticsLabel('Send'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Check your internet'), findsOneWidget);
      place.reachable = true;
      await tester.tap(find.bySemanticsLabel('Send'));
      await tester.pumpAndSettle();
      expect(exchange.sounds, hasLength(1));
      await eva.session.sendRecording(
        me,
        key: 'c',
        sound: pack(tone(12))!,
        length: const Duration(seconds: 12),
      );
      await tester.pump(const Duration(seconds: 21));
      await tester.pumpAndSettle();
      await look(tester, 'exchange-voice-$wide');
      await tester.tap(find.bySemanticsLabel('Play, 0:12'));
      await tester.pumpAndSettle();
      expect(sounds.played, 2);
      exchange.sounds.clear();
      await tester.tap(find.bySemanticsLabel('Play, 0:03'));
      await tester.pumpAndSettle();
      expect(find.textContaining('no longer there'), findsOneWidget);

      // The learner calls. Nobody answers, then somebody does and hangs up.
      Future<void> tap(String label) async {
        await tester.tap(find.bySemanticsLabel(label));
        await tester.pumpAndSettle();
      }

      await tap('Call');
      await look(tester, 'call-choice-$wide');
      await press(tester, 'Voice call');
      expect(find.text('Calling Eva'), findsOneWidget);
      expect((FakeLine.last!.microphone, FakeLine.last!.camera), (true, false));
      exchange.call = null; // The minute is over.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.text('Eva did not answer.'), findsOneWidget);
      expect(FakeLine.last!.left, isTrue);
      await press(tester, 'Back to the chat');
      // Hung up before the call has begun: it must not ring afterwards.
      await tap('Call');
      await tester.tap(find.text('Voice call').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tap('Hang up');
      expect((exchange.call, FakeLine.last!.left), (null, true));
      await tap('Call');
      await press(tester, 'Video call');
      final line = FakeLine.last!;
      expect((line.microphone, line.camera, line.ticket), (true, true, 'wss://x for$me'));
      line.change(() => line.together = true);
      await tester.pump();
      for (var n = 0; n < 3; n++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(find.text('0:03 of 30:00'), findsOneWidget);
      await look(tester, 'call-video-$wide');
      await tap('Turn the camera off');
      expect(line.camera, isFalse);
      FakeLine.allowed = false;
      await tap('Turn the camera on');
      expect(find.text('Aditok cannot use the camera.'), findsOneWidget);
      FakeLine.allowed = true;
      await tap('Turn the camera on');
      // Whoever looks at something else is not seen.
      for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pumpAndSettle();
      expect((line.camera, line.left), (false, false));
      for (final state in [AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      line.change(() => line.searching = true);
      await tester.pump();
      expect(find.text('Looking for the connection'), findsOneWidget);
      line.change(() => line.searching = false);
      for (var n = 0; n < 1800 && !line.left; n++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(find.textContaining('30 minutes long'), findsOneWidget);
      expect(exchange.call, isNull);
      await press(tester, 'Back to the chat');

      // Eva calls: once refused, once taken, and ended by going to the report.
      await eva.session.call(me, video: true, answer: false);
      await tester.pump(const Duration(seconds: 21));
      await tester.pumpAndSettle();
      expect(find.text('Eva is calling with video.'), findsOneWidget);
      await look(tester, 'call-ringing-$wide');
      await press(tester, 'Not now');
      expect(exchange.call, isNull);
      expect(find.textContaining('is calling'), findsNothing);
      await eva.session.call(me, video: false, answer: false);
      await tester.pump(const Duration(seconds: 21));
      await tester.pumpAndSettle();
      await press(tester, 'Answer');
      expect(exchange.call!.answered, isTrue);
      expect(FakeLine.last!.camera, isFalse);
      await tap('Hang up and block or report');
      expect((exchange.call, FakeLine.last!.left), (null, true));
      expect(find.text('Report and block'), findsOneWidget);
      await tap('Block or report');

      await tester.tap(find.bySemanticsLabel('Block or report'));
      await tester.pumpAndSettle();
      await look(tester, 'exchange-safety-$wide');
      await press(tester, 'Report and block');
      expect(find.text('Choose a reason first.').hitTestable(), findsOneWidget);
      await press(tester, 'Asks for money or data');
      await press(tester, 'Report and block');
      expect(jsonEncode(exchange.reports.single), contains('"reason":"money"'));
      expect(find.text('Eva'), findsNothing);

      // A friend's code, made here or opened from a link.
      await press(tester, 'Invite a friend');
      await press(tester, 'Make a code');
      expect(find.text('CODE 0002'), findsOneWidget);
      await look(tester, 'invite-$wide');
      await press(tester, 'Take the code back');
      expect(find.text('CODE 0002'), findsNothing);
      final code = (await mia.session.invites(make: true)).single.code;
      phone.session.openLink(Uri.parse('aditok://friend/$code'));
      await tester.pumpAndSettle();
      await look(tester, 'link-$wide');
      await press(tester, 'Open the chat');
      expect(find.text('Mia'), findsOneWidget);
      expect(find.bySemanticsLabel('Record a voice message'), findsOneWidget);
      await back(tester);
      expect(find.text('Open the chat'), findsNothing);

      await press(tester, 'Leave the exchange');
      await press(tester, 'Leave the exchange');
      expect(find.text('Join the exchange'), findsOneWidget);
      expect(exchange.people.keys, isNot(contains(me)));
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });
  }
}
