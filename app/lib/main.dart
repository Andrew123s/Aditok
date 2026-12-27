import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'parts.dart';
import 'screens/shell.dart';
import 'screens/start.dart';
import 'session.dart';
import 'theme.dart';

/// Set with --dart-define=ADITOK_API=https://... The default is a backend on this computer,
/// which an Android emulator reaches at 10.0.2.2.
const _configured = String.fromEnvironment('ADITOK_API');

Uri _backend() {
  if (_configured.isNotEmpty) return Uri.parse(_configured);
  final android = defaultTargetPlatform == TargetPlatform.android;
  return Uri.parse(android ? 'http://10.0.2.2:8000' : 'http://localhost:8000');
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final session = Session(
    api: Api(_backend(), http.Client()),
    tokens: SecureTokenStore(),
    settings: SharedPreferencesAsync(),
  );
  runApp(AditokApp(session: session));
  session.start();
}

class AditokApp extends StatelessWidget {
  const AditokApp({super.key, required this.session});

  final Session session;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) => MaterialApp(
      title: 'Aditok',
      debugShowCheckedModeBanner: false,
      theme: aditokTheme(Brightness.light),
      darkTheme: aditokTheme(Brightness.dark),
      themeMode: switch (session.dark) {
        null => ThemeMode.system,
        true => ThemeMode.dark,
        false => ThemeMode.light,
      },
      home: switch (session.stage) {
        Stage.starting => const Scaffold(body: Center(child: Logo(size: 76))),
        Stage.startFailed => Scaffold(
          body: Problem(message: session.problem, retry: session.start),
        ),
        Stage.signedOut => Welcome(session: session),
        Stage.ready => Shell(session: session),
      },
    ),
  );
}
