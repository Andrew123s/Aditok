import 'package:flutter/foundation.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'parts.dart';
import 'screens/connect.dart';
import 'screens/shell.dart';
import 'screens/start.dart';
import 'server.dart';
import 'session.dart';
import 'sound.dart';
import 'theme.dart';

/// Set with --dart-define=ADITOK_API=https://... Without it, a packaged desktop app starts its own
/// backend, a packaged phone app asks where the computer is, and development uses this computer,
/// which an Android emulator reaches at 10.0.2.2.
const _configured = String.fromEnvironment('ADITOK_API');

Server _server(SharedPreferencesAsync settings, http.Client client) {
  if (_configured.isNotEmpty) return FixedServer(Uri.parse(_configured));
  final phone = switch (defaultTargetPlatform) {
    TargetPlatform.android || TargetPlatform.iOS => true,
    _ => false,
  };
  if (phone && !kDebugMode) return HomeServer(settings, client);
  if (!phone && BundledServer.exists) return BundledServer(client);
  final android = defaultTargetPlatform == TargetPlatform.android;
  return FixedServer(Uri.parse(android ? 'http://10.0.2.2:8000' : 'http://localhost:8000'));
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
  final settings = SharedPreferencesAsync();
  final client = http.Client();
  final session = Session(
    api: Api(client),
    server: _server(settings, client),
    tokens: SecureTokenStore(),
    settings: settings,
    sounds: DeviceSounds(),
    zone: _zone,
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
        Stage.starting => Scaffold(
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Logo(size: 76),
                if (session.isServer) ...[
                  const SizedBox(height: 24),
                  const Text('Getting your lessons ready. The first time takes longer.'),
                ],
              ],
            ),
          ),
        ),
        Stage.startFailed => Scaffold(
          body: Problem(
            message: session.problem,
            retry: session.start,
            other: session.canChangeServer ? ('Change the address', session.changeServer) : null,
          ),
        ),
        Stage.noServer => Connect(session: session),
        Stage.signedOut => Welcome(session: session),
        Stage.ready => Shell(session: session),
      },
    ),
  );
}
