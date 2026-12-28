// Draws the main screens to PNG files: flutter test tool/screens_test.dart
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../test/support.dart';

void main() {
  setUpAll(loadFonts);
  final folder = Platform.environment['SCREENS'] ?? 'build/screens';

  Future<void> shoot(WidgetTester tester, String name) async {
    final view = tester.binding.renderViews.first;
    await tester.runAsync(() async {
      final layer = view.debugLayer! as OffsetLayer;
      final image = await layer.toImage(Offset.zero & view.size);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('$folder/$name.png')..createSync(recursive: true);
      file.writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  }

  for (final (name, size, dark, scale) in [
    ('phone', const Size(390, 844), false, 1.0),
    ('phone-dark', const Size(390, 844), true, 1.0),
    ('phone-large-text', const Size(320, 700), false, 2.0),
    ('desktop', const Size(1280, 800), false, 1.0),
    ('desktop-dark', const Size(1280, 800), true, 1.0),
  ]) {
    testWidgets(name, (tester) async {
      debugDisableShadows = false;
      final server = FakeServer()..missed = true;
      final session = server.session(token: null);
      await openApp(tester, session, size: size, textScale: scale);
      await session.setDark(dark);
      await tester.pumpAndSettle();
      await shoot(tester, '$name-1-welcome');
      await press(tester, 'Choose a language');
      await press(tester, 'German');
      await press(tester, 'Beginner');
      await shoot(tester, '$name-2-setup');
      await tester.enterText(find.byType(TextField), 'Ada');
      await press(tester, 'I am 16 or older');
      await press(tester, 'Start learning');
      await shoot(tester, '$name-3-home');
      await press(tester, 'Learn');
      await shoot(tester, '$name-4-learn');
      await press(tester, 'Profile');
      await shoot(tester, '$name-5-profile');
      await press(tester, 'Home');
      server.missed = false;
      await press(tester, 'Start, 5 minutes');
      await shoot(tester, '$name-6-lesson');
      debugDisableShadows = true;
    });
  }
}
