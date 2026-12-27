import 'package:aditok/screens/connect.dart';
import 'package:aditok/server.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support.dart';

void main() {
  setUpAll(loadFonts);

  test('an address is read the way people type it', () {
    for (final typed in ['192.168.0.10', ' 192.168.0.10:8317 ', 'http://192.168.0.10/']) {
      expect('${HomeServer.read(typed)}', 'http://192.168.0.10:8317');
    }
    expect('${HomeServer.read('10.0.2.2:8000')}', 'http://10.0.2.2:8000');
    for (final typed in ['', '192.168 0.10', '192.168.0.10:abc']) {
      expect(HomeServer.read(typed), isNull);
    }
  });

  testWidgets('a phone asks for the computer, remembers it, and can change it', (tester) async {
    final server = FakeServer()..offline = true;
    final session = server.session(phone: true);
    await openApp(tester, session);
    expect(find.byType(Connect), findsOneWidget);
    await tester.enterText(find.byType(TextField), '192.168.0.10');
    await press(tester, 'Connect');
    expect(find.textContaining('No answer from that address'), findsOneWidget);
    server.offline = false;
    await press(tester, 'Connect');
    expect(find.text('Your next lesson'), findsOneWidget);

    server.offline = true;
    await session.start();
    await tester.pumpAndSettle();
    await press(tester, 'Change the address');
    expect(find.byType(Connect), findsOneWidget);
    server.offline = false;
    await session.start();
    await tester.pumpAndSettle();
    expect(find.text('Your next lesson'), findsOneWidget);
  });

  testWidgets('the connect screen fits a small phone with large text', (tester) async {
    await openApp(
      tester,
      FakeServer().session(phone: true),
      size: const Size(320, 568),
      textScale: 2,
    );
    expect(tester.takeException(), isNull);
  });
}
