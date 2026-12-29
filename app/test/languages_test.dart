import 'package:aditok/api.dart';
import 'package:aditok/engine/engine.dart';
import 'package:aditok/engine/store.dart';
import 'package:aditok/language.dart';
import 'package:aditok/main.dart';
import 'package:aditok/parts.dart';
import 'package:aditok/screens/nav.dart';
import 'package:aditok/screens/words.dart';
import 'package:aditok/theme.dart';
import 'package:flutter/services.dart';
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

  testWidgets('a level shows the lessons of one unit, and of others when tapped', (tester) async {
    await open(tester);
    await press(tester, 'Choose a language');
    await press(tester, 'Spanish');
    await press(tester, 'Upper intermediate');
    await introduce(tester);
    await go(tester, Area.learn);
    Finder lessons(String unit) => find.descendant(
      of: find.ancestor(of: find.text(unit), matching: find.byType(Panel)),
      matching: find.textContaining(' min'),
    );
    for (final level in ['C1', 'B2']) {
      await press(tester, level);
      expect(find.textContaining(' min'), findsWidgets, reason: level);
    }
    const unit = 'Theatre, music and film';
    await press(tester, unit);
    expect(lessons(unit), findsNWidgets(9));
    await press(tester, unit);
    expect(lessons(unit), findsNothing);
  });

  testWidgets('every new page opens, on a small phone with large text too', (tester) async {
    await open(tester);
    await press(tester, 'Choose a language');
    await press(tester, 'Spanish');
    await press(tester, 'Intermediate');
    await introduce(tester);
    tester.view.physicalSize = const Size(320, 640);
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    await tester.pumpAndSettle();

    await go(tester, Area.learn);
    await press(tester, 'A path to your goal');
    expect(find.text('Mara needs a key first'), findsOneWidget);
    await back(tester);
    await go(tester, Area.practice);
    await press(tester, 'More exercises');
    expect(find.text('Mara needs a key first'), findsOneWidget);
    await back(tester);
    await go(tester, Area.profile);
    await press(tester, 'Voice and region');
    await press(tester, 'Argentina');
    await back(tester);
    await press(tester, 'Voice and region');
    expect(tester.widget<Choice>(find.widgetWithText(Choice, 'Argentina')).chosen, isTrue);
  });

  testWidgets('an exam is taken without hints and marked at the end', (tester) async {
    await open(tester);
    await press(tester, 'Choose a language');
    await press(tester, 'French');
    await press(tester, 'Elementary');
    await introduce(tester);
    await go(tester, Area.practice);
    await press(tester, 'Exam practice');
    expect(find.text('DELF A2'), findsOneWidget);
    await press(tester, 'Start the test');
    expect(find.text('Something wrong here?'), findsNothing);
    // The first part runs out of time, and the second is skipped.
    await tester.pump(const Duration(minutes: 10));
    expect(find.text('Reading'), findsOneWidget);
    while (find.text('Skip').evaluate().isNotEmpty) {
      await tester.tap(find.text('Skip'));
      await tester.pumpAndSettle();
    }
    expect(find.text('What went wrong'), findsOneWidget);
    expect(find.textContaining('0 of 12'), findsOneWidget);
    await press(tester, 'Done');
    expect(find.text('Your results'), findsOneWidget);
  });

  test('a line runs the way its first word does', () {
    expect(directionOf('١) ماذا قالت؟'), TextDirection.rtl);
    expect(directionOf('What does "سلام" mean?'), TextDirection.ltr);
    expect(directionOf('15. Привет!'), TextDirection.ltr);
  });

  testWidgets('a word in a text can be tapped, in Chinese too', (tester) async {
    await open(tester);
    await press(tester, 'Choose a language');
    await press(tester, 'Mandarin Chinese');
    await press(tester, 'Beginner');
    await introduce(tester);
    final session = tester.widget<AditokApp>(find.byType(AditokApp)).session;
    await tester.pumpWidget(
      MaterialApp(
        theme: aditokTheme(Brightness.light),
        builder: (_, child) => Speaking(study: session.study, child: child!),
        home: Scaffold(body: Readable('我喝水。', session: session)),
      ),
    );
    final text = tester.getRect(find.text('我喝水。'));
    await tester.tapAt(Offset(text.left + text.width * 0.62, text.center.dy));
    await tester.pumpAndSettle();
    expect(find.text('water'), findsOneWidget);
    await press(tester, 'Save word');
    expect((await session.words()).map((w) => w.target), contains('水'));
  });

  test('a backup brings everything back on another device', () async {
    Engine device() => Engine(
      store: Store(''),
      shelf: shelf,
      read: readCourseFile,
      http: MockClient((_) async => throw http.ClientException('offline')),
      keys: MemoryKeys(),
    );
    final phone = phoneSession(device());
    await phone.start();
    final all = await phone.studies();
    Study named(String code) => all.firstWhere((s) => s.code == code);
    await phone.join(name: 'Ada', goal: 'Work', minutes: 30, study: named('tr'), level: 'B1');
    await phone.saveWord('kapı', 'door', 'own');
    await phone.choose(named('hi'), level: 'A2');
    await phone.setVariety('x');
    final file = await phone.backup();

    final computer = phoneSession(device());
    await computer.start();
    await computer.join(name: 'Other', goal: 'Travel', minutes: 5, study: named('it'), level: 'A1');
    await expectLater(computer.restore(Uint8List(5)), throwsA(isA<ApiException>()));
    expect(computer.name, 'Other');
    await computer.restore(file);
    expect((computer.name, computer.study.code, computer.study.level), ('Ada', 'hi', 'A2'));
    await computer.choose(named('tr'));
    expect(computer.study.level, 'B1');
    expect((await computer.words()).single.meaning, 'door');
  });
}
