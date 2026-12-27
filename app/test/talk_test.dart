import 'package:aditok/screens/nav.dart';
import 'package:aditok/screens/talk.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support.dart';

Finder get mic => find.bySemanticsLabel('Tap to answer');
Finder get done => find.bySemanticsLabel('Tap when you are done');
void main() {
  late FakeServer server;

  setUpAll(loadFonts);
  setUp(() => server = FakeServer());

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> start(WidgetTester tester, {Size size = const Size(390, 844)}) async {
    await openApp(tester, server.session(), size: size);
    await go(tester, Area.speak);
    await press(tester, 'Start talking');
  }

  testWidgets('a spoken mistake is corrected, said again and reported', (tester) async {
    await start(tester);
    expect(server.sounds.played, 1);
    await tap(tester, mic);
    expect(find.textContaining('Pause as long as you like'), findsOneWidget);
    await tap(tester, done);
    expect(server.sounds.played, 2);
    expect(find.text('One small thing'), findsOneWidget);
    expect(find.textContaining('I heard ein'), findsOneWidget);
    await press(tester, 'Say it again');
    expect(find.text('Say the sentence again'), findsOneWidget);
    await tap(tester, done);
    expect(find.text('Yes, that is it.'), findsOneWidget);
    expect(find.text('One small thing'), findsNothing);
    await press(tester, 'End');
    await press(tester, 'Done');
    expect(find.text('Start talking'), findsOneWidget);
    expect(server.calls.where((c) => c.endsWith('/end')), hasLength(1));
  });

  testWidgets('the learner can say that a correction is wrong', (tester) async {
    await start(tester);
    await tap(tester, mic);
    await tap(tester, done);
    await press(tester, 'I said it right');
    expect(find.textContaining('will not count as a mistake'), findsOneWidget);
    expect(server.calls.where((c) => c.endsWith('/dispute')), hasLength(1));
  });

  testWidgets('silence and a blocked microphone are explained', (tester) async {
    server.clearSpeech = false;
    await start(tester);
    await tap(tester, mic);
    await tap(tester, done);
    expect(find.textContaining('did not hear any words'), findsOneWidget);
    server.sounds.allowed = false;
    await tap(tester, mic);
    expect(find.textContaining('cannot use the microphone'), findsOneWidget);
  });

  testWidgets('holding the space bar talks on a computer', (tester) async {
    await start(tester, size: const Size(1280, 800));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(server.sounds.recording, isTrue);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(server.sounds.recording, isFalse);
    expect(server.calls.where((c) => c.endsWith('/turns')), hasLength(1));
  });

  testWidgets('leaving with the back button also ends the conversation', (tester) async {
    await start(tester);
    await back(tester);
    expect(find.byType(TalkScreen), findsNothing);
    expect(server.calls.where((c) => c.endsWith('/end')), hasLength(1));
  });

  testWidgets('without a key the app says how to get one', (tester) async {
    server.mara = false;
    await openApp(tester, server.session());
    await go(tester, Area.speak);
    expect(find.text('Mara needs a key first'), findsOneWidget);
    expect(find.text('Start talking'), findsNothing);
  });

  testWidgets('a word is reviewed with its article first', (tester) async {
    await openApp(tester, server.session());
    await go(tester, Area.library);
    await press(tester, 'die');
    expect(find.text('It is der, not die.'), findsOneWidget);
    await press(tester, 'Again');
    expect(server.calls.where((c) => c.endsWith('/review')), hasLength(1));
    await press(tester, 'Show the meaning');
    expect(find.text('to come'), findsWidgets);
  });

  testWidgets('each kind of exercise can be answered', (tester) async {
    await openApp(tester, server.session());
    await go(tester, Area.practice);
    await press(tester, 'Start, 5 minutes');
    for (final activity in FakeServer.replies['practice']['activities']) {
      final kind = activity['kind'] as String, body = activity['body'];
      if (kind == 'type' || kind == 'dictate') {
        await tester.enterText(find.byType(TextField), 'Ich wohne in Berlin');
      } else {
        await press(tester, (body['tiles'] ?? body['options'])[0]);
      }
      await press(tester, 'Check answer');
      await press(tester, 'Check answer');
      await press(tester, 'Leave it for later');
    }
    expect(find.text('Done'), findsOneWidget);
  });

  testWidgets('the starting point is found', (tester) async {
    await openApp(tester, server.session());
    await go(tester, Area.learn);
    await press(tester, 'Find my starting point');
    await press(tester, 'I do not know');
    await press(tester, 'Stop here and show my starting point');
    expect(find.text('Numbers and details'), findsOneWidget);
  });

  testWidgets('writing gets corrections and comments', (tester) async {
    await openApp(tester, server.session());
    await go(tester, Area.practice);
    await press(tester, 'Writing');
    await tester.enterText(find.byType(TextField), 'Ich habe ein Bruder.');
    await press(tester, 'Get feedback');
    expect(find.textContaining('You wrote ein'), findsOneWidget);
  });
}
