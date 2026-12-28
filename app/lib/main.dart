import 'package:flutter/foundation.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'language.dart';
import 'parts.dart';
import 'screens/shell.dart';
import 'screens/start.dart';
import 'server.dart';
import 'session.dart';
import 'sound.dart';
import 'theme.dart';

/// Set with --dart-define=ADITOK_API=https://... to use a server. Without it a phone app holds
/// everything itself, a packaged desktop app starts its own backend, and development on a computer
/// uses the backend that runs there.
const _configured = String.fromEnvironment('ADITOK_API');

Session _session() {
  final internet = http.Client();
  final phone = switch (defaultTargetPlatform) {
    TargetPlatform.android || TargetPlatform.iOS => true,
    _ => false,
  };
  final here = phone && _configured.isEmpty ? OnDevice(internet) : null;
  return Session(
    api: Api(here ?? internet),
    server:
        here ??
        (_configured.isEmpty && BundledServer.exists
            ? BundledServer(internet)
            : FixedServer(Uri.parse(_configured.isEmpty ? 'http://localhost:8000' : _configured))),
    tokens: here ?? SecureTokenStore(),
    settings: SharedPreferencesAsync(),
    sounds: DeviceSounds(),
    zone: _zone,
  );
}

Future<String?> _zone() async {
  try {
    return (await FlutterTimezone.getLocalTimezone()).identifier;
  } on Exception {
    return null;
  }
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final session = _session();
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
        Stage.starting => Scaffold(
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Logo(size: 76),
                if (session.usesOwnKeys) ...[
                  const SizedBox(height: 24),
                  const Text('Getting your lessons ready. The first time takes longer.'),
                ],
              ],
            ),
          ),
        ),
        Stage.startFailed => Scaffold(
          body: Problem(message: session.problem, retry: session.start),
        ),
        Stage.signedOut => Welcome(session: session),
        // Another language is a fresh start for every screen.
        Stage.ready => Shell(key: ValueKey(session.courseId), session: session),
      },
      builder: (context, child) =>
          session.stage == Stage.ready ? Speaking(study: session.study, child: child!) : child!,
    ),
  );
}
