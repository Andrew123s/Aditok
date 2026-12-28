import 'package:aditok/engine/engine.dart';
import 'package:aditok/engine/store.dart';
import 'package:aditok/parts.dart';
import 'package:aditok/screens/nav.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import 'courses_test.dart' show shelf;
import 'engine_test.dart' show MemoryKeys, readCourseFile;
import 'support.dart';

/// The whole app with every course, on a phone without internet.
void main() {
  setUpAll(loadFonts);

  late Engine engine;
  Future<void> open(WidgetTester tester) async {
    engine = Engine(
      store: Store(''),
      shelf: shelf,
      read: readCourseFile,
      http: MockClient((_) async => throw http.ClientException('offline')),
      keys: MemoryKeys(),
    );
    await openApp(tester, phoneSession(engine));
  }

  Future<void> introduce(WidgetTester tester) async {
    await tester.enterText(find.byType(TextField), 'Ada');
    await press(tester, 'I am 16 or older');
    await press(tester, 'Start learning');
  }

  Future<void> seeEverything(WidgetTester tester, String where) async {
    for (final area in Area.values) {
      await go(tester, area);
      expect(tester.takeException(), isNull, reason: '$where, $area');
    }
    await go(tester, Area.home);
    final start = find.textContaining('Start, ').evaluate().single.widget as Text;
    await press(tester, start.data!);
    expect(tester.takeException(), isNull, reason: '$where, lesson');
  }

  final names = {for (final c in shelf) c.name}.toList()..sort();
  const starts = ['Beginner', 'Intermediate', 'Advanced', 'Mastery', 'First words'];
  for (final (i, name) in names.indexed) {
    final level = starts[i % starts.length];
    testWidgets('$name is chosen, started at "$level", and shown on every page', (tester) async {
      await open(tester);
      await press(tester, 'Choose a language');
      await press(tester, name);
      if (name == 'English') await press(tester, 'Arabic');
      await press(tester, level);
      await introduce(tester);
      expect(find.text('Your next lesson'), findsOneWidget);
      await seeEverything(tester, name);
    });
  }

  testWidgets('without a level the placement test comes first', (tester) async {
    await open(tester);
    await press(tester, 'Choose a language');
    await press(tester, 'Japanese');
    await press(tester, 'Take the placement test');
    await introduce(tester);
    expect(find.text('I do not know'), findsOneWidget);
    for (var i = 0; i < 12 && find.text('Done').evaluate().isEmpty; i++) {
      await press(tester, 'I do not know');
    }
    await press(tester, 'Done');
    expect(find.text('Your next lesson'), findsOneWidget);
  });

  testWidgets('language and level change in Profile, and each keeps its progress', (tester) async {
    await open(tester);
    await press(tester, 'Choose a language');
    await press(tester, 'Spanish');
    await press(tester, 'Beginner');
    await introduce(tester);

    await go(tester, Area.profile);
    await press(tester, 'Change language or level');
    await press(tester, 'Learn another language');
    await press(tester, 'Korean');
    await press(tester, 'Upper intermediate');
    await go(tester, Area.profile);
    expect(find.textContaining('Korean'), findsWidgets);
    await press(tester, 'Change language or level');
    expect(find.textContaining('B2: 0 of'), findsOneWidget);
    expect(find.textContaining('A1: 0 of'), findsOneWidget);

    await press(tester, 'Continue Spanish');
    await go(tester, Area.profile);
    await press(tester, 'Change language or level');
    // The language in use is not always the first in the list.
    final spanish = find.ancestor(
      of: find.textContaining('A1: 0 of'),
      matching: find.byType(Panel),
    );
    final change = find.descendant(of: spanish, matching: find.text('Change the level'));
    await tester.ensureVisible(change);
    await tester.tap(change);
    await tester.pumpAndSettle();
    await press(tester, 'Mastery');
    await go(tester, Area.profile);
    await press(tester, 'Change language or level');
    expect(find.textContaining('C2: 0 of'), findsOneWidget);
    expect(find.textContaining('B2: 0 of'), findsOneWidget);
  });
}
