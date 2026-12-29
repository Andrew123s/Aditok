import 'package:aditok/api.dart';
import 'package:aditok/screens/home.dart';
import 'package:aditok/screens/lesson.dart';
import 'package:aditok/screens/nav.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support.dart';

void main() {
  late FakeServer server;

  setUpAll(loadFonts);
  setUp(() => server = FakeServer());

  Future<void> build(WidgetTester tester, String sentence) async {
    for (final word in sentence.split(' ')) {
      await press(tester, word);
    }
    await press(tester, 'Check answer');
  }

  testWidgets('a new learner signs up and reaches Home', (tester) async {
    final session = server.session(token: null);
    await openApp(tester, session);
    await press(tester, 'Choose a language');
    await press(tester, 'German');
    await press(tester, 'Beginner');
    await press(tester, 'Start learning');
    expect(find.text('Tell Aditok what to call you.'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Ada');
    await press(tester, 'Start learning');
    expect(find.textContaining('16 and over'), findsOneWidget);
    expect(server.calls, isNot(contains('POST /v1/guest')));
    await press(tester, 'I am 16 or older');
    await press(tester, 'Start learning');
    expect(find.text('Your next lesson'), findsOneWidget);
    expect((session.tokens as MemoryTokens).token, 'token');
  });

  testWidgets('a wrong ending gets a hint, then counts as helped', (tester) async {
    await openApp(tester, server.session());
    await press(tester, 'Start, 5 minutes');
    await build(tester, 'Ich habe ein Bruder');
    expect(find.textContaining('which form follows habe'), findsOneWidget);
    expect(find.text('Next'), findsNothing);
    await press(tester, 'ein');
    await press(tester, 'Bruder');
    await build(tester, 'einen Bruder');
    expect(find.textContaining('der words take einen'), findsOneWidget);
    expect([for (final a in server.attempts) a['help_used']], [false, true]);
    await press(tester, 'Next');
    await build(tester, 'ein');
    await press(tester, 'Next');
    expect(find.textContaining('1 of 2 right on the first try'), findsOneWidget);
    await press(tester, 'Done');
    expect(find.text('Your next lesson'), findsOneWidget);
  });

  testWidgets('the other words stay in place when one is used', (tester) async {
    await openApp(tester, server.session());
    await press(tester, 'Start, 5 minutes');
    final before = tester.getTopLeft(find.text('eine'));
    await press(tester, 'habe');
    expect(tester.getTopLeft(find.text('eine')), before);
  });

  testWidgets('an answer whose reply was lost is sent again under the same id', (tester) async {
    await openApp(tester, server.session());
    await press(tester, 'Start, 5 minutes');
    server.loseReplies = 1;
    await build(tester, 'Ich habe einen Bruder');
    expect(find.textContaining('cannot reach its server'), findsOneWidget);
    await press(tester, 'Send again');
    expect(find.text('Next'), findsOneWidget);
    expect(server.attempts[0]['id'], server.attempts[1]['id']);
    expect(server.attempts[1]['help_used'], isFalse);
  });

  testWidgets('Home opens with the missed sentence and starts there', (tester) async {
    server.missed = true;
    await openApp(tester, server.session());
    expect(find.bySemanticsLabel('Ich habe ein, missing part, Bruder.'), findsOneWidget);
    expect(find.textContaining('4 times this week'), findsOneWidget);
    await press(tester, 'Start, 5 minutes');
    expect(find.text('He has a child.'), findsOneWidget);
  });

  testWidgets('without a connection the app says so and recovers', (tester) async {
    server.offline = true;
    final session = server.session();
    await openApp(tester, session);
    expect(find.textContaining('cannot reach its server'), findsOneWidget);
    server.offline = false;
    await press(tester, 'Try again');
    expect(find.text('Your next lesson'), findsOneWidget);
    expect((session.tokens as MemoryTokens).token, 'token');
  });

  testWidgets('an account deleted elsewhere returns to the welcome page', (tester) async {
    server.deleted = true;
    final session = server.session();
    await openApp(tester, session);
    expect(find.text('Choose a language'), findsOneWidget);
    expect((session.tokens as MemoryTokens).token, isNull);
  });

  testWidgets('deleting asks first', (tester) async {
    await openApp(tester, server.session());
    await go(tester, Area.profile);
    await press(tester, 'Delete my account');
    expect(server.calls, isNot(contains('DELETE /v1/me')));
    await press(tester, 'Delete for good');
    expect(server.calls, contains('DELETE /v1/me'));
    expect(find.text('Choose a language'), findsOneWidget);
  });

  testWidgets('dark mode is remembered on the device', (tester) async {
    final session = server.session();
    await openApp(tester, session);
    await go(tester, Area.profile);
    await press(tester, 'Dark mode');
    expect(session.dark, isTrue);
    expect(await session.settings.getBool('dark'), isTrue);
  });

  testWidgets('a lesson can be done with the keyboard', (tester) async {
    await openApp(tester, server.session(), size: const Size(1440, 900));
    await press(tester, 'Start, 5 minutes');
    for (final word in 'Ich habe einen Bruder'.split(' ')) {
      Focus.of(tester.element(find.text(word).hitTestable())).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
    }
    Focus.of(tester.element(find.text('Check answer'))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(find.text('Next'), findsOneWidget);
  });

  // An overflow is reported as an error, so these fail if anything does not fit.
  for (final (name, size, scale) in [
    ('small phone with double-size text', const Size(320, 568), 2.0),
    ('phone', const Size(390, 844), 1.0),
    ('desktop', const Size(1440, 900), 1.0),
    ('just wide enough for the sidebar', const Size(800, 600), 1.5),
  ]) {
    testWidgets('every page fits: $name', (tester) async {
      server.missed = true;
      await openApp(tester, server.session(), size: size, textScale: scale);
      for (final area in Area.values) {
        await go(tester, area);
      }
      await go(tester, Area.home);
      await press(tester, 'Start, 5 minutes');
      await tester.scrollUntilVisible(
        find.text('einen'),
        100,
        scrollable: find.byType(Scrollable).first,
      );
    });
    testWidgets('the first pages fit: $name', (tester) async {
      await openApp(tester, server.session(token: null), size: size, textScale: scale);
      await press(tester, 'Choose a language');
      await press(tester, 'German');
      await press(tester, 'Beginner');
      expect(find.byType(TextField), findsOneWidget);
    });
  }

  for (final dark in [false, true]) {
    testWidgets('contrast, sizes and names of controls: ${dark ? 'dark' : 'light'}', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      server.missed = true;
      final session = server.session();
      await openApp(tester, session);
      await session.setDark(dark);
      await tester.pumpAndSettle();
      Future<void> check() async {
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      }

      await check();
      for (final area in Area.values) {
        await go(tester, area);
        await check();
      }
      await go(tester, Area.speak);
      await press(tester, 'Start talking');
      await check();
      await press(tester, 'Type');
      await tester.enterText(find.byType(TextField), 'Ich habe ein Bruder.');
      await press(tester, 'Send');
      await check();
      await press(tester, 'End');
      await check();
      await press(tester, 'Done');
      await go(tester, Area.profile);
      await press(tester, 'Change language or level');
      await check();
      await press(tester, 'Change the level');
      await check();
      await back(tester);
      await press(tester, 'Learn another language');
      await check();
      await back(tester);
      await back(tester);
      await go(tester, Area.home);
      await press(tester, 'Start, 5 minutes');
      await check();
      handle.dispose();
    });
  }

  test('a lesson starts with the missed exercise and skips solved ones', () {
    Exercise exercise(String id, bool done) => Exercise({
      'id': id,
      'version_id': id,
      'kind': 'build',
      'done': done,
      'body': {'prompt': '', 'tiles': <String>[]},
    });
    final all = [exercise('a', true), exercise('b', false), exercise('c', true)];
    List<String> ids(String? first) => [for (final e in plan(all, first)) e.id];
    expect(ids('c'), ['c', 'b']);
    expect(ids(null), ['b']);
    expect(plan([all[0], all[2]], null), hasLength(2));
  });

  test('the greeting follows the clock', () {
    expect(greeting(DateTime(2027, 1, 1, 8)), 'Good morning');
    expect(greeting(DateTime(2027, 1, 1, 13)), 'Good afternoon');
    expect(greeting(DateTime(2027, 1, 1, 23)), 'Good evening');
  });
}
