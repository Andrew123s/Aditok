import 'dart:async';
import 'dart:io' show Platform;

import 'package:app_links/app_links.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'check.dart';
import 'language.dart';
import 'parts.dart';
import 'screens/shell.dart';
import 'screens/start.dart';
import 'server.dart';
import 'session.dart';
import 'sound.dart';
import 'line.dart';
import 'theme.dart';

/// Set with --dart-define=ADITOK_API=https://... to use a server. Without it the app holds
/// everything itself, on phones and on computers.
const _configured = String.fromEnvironment('ADITOK_API');

Session _session() {
  final internet = http.Client();
  final here = _configured.isEmpty ? OnDevice(internet) : null;
  return Session(
    api: Api(here ?? internet),
    server: here ?? FixedServer(Uri.parse(_configured)),
    tokens: here ?? SecureTokenStore(),
    settings: SharedPreferencesAsync(),
    sounds: DeviceSounds(),
    newLine: LiveKitLine.new,
    shareText: Platform.isAndroid ? _share : null,
    zone: _zone,
  );
}

Future<void> _share(String text) =>
    const MethodChannel('aditok/files').invokeMethod('share', {'text': text});

Future<String?> _zone() async {
  try {
    return (await FlutterTimezone.getLocalTimezone()).identifier;
  } on Exception {
    return null;
  }
}

void main(List<String> arguments) {
  WidgetsFlutterBinding.ensureInitialized();
  if (arguments case ['--check', final folder]) {
    check(folder);
    return;
  }
  final session = _session();
  runApp(AditokApp(session: session));
  session.start();
  // A friend's link opens the app: aditok://friend/CODE.
  AppLinks().uriLinkStream.listen(session.openLink, onError: (_) {});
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
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 20),
                    child: Text(
                      'Getting your lessons ready. The first time takes longer.',
                      textAlign: TextAlign.center,
                    ),
                  ),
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
