import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:aditok/engine/engine.dart';
import 'package:aditok/engine/packs.dart';
import 'package:aditok/engine/store.dart';
import 'package:aditok/engine/voice.dart';
import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'engine_test.dart' show MemoryKeys, germanA1, readCourseFile;
import 'support.dart';

class _LaterVoice implements Voice {
  bool here = false;

  @override
  bool speaks(String language) => here;

  @override
  Future<Uint8List> say(String text, String language, {bool slow = false, int speaker = 1}) =>
      throw StateError('not asked for');
}

void main() {
  setUpAll(loadFonts);

  late Directory folder;
  late Uint8List packed;
  late Pack pack;
  late int changes;
  late List<String?> asked;

  // Longer than the blocks of tar and the pieces of a download.
  final chance = Random(1);
  final model = Uint8List.fromList(List.generate(70001, (_) => chance.nextInt(256)));

  setUp(() {
    folder = Directory.systemTemp.createTempSync('packs');
    addTearDown(() => folder.deleteSync(recursive: true));
    final tar = TarEncoder().encodeBytes(
      Archive()
        ..add(ArchiveFile.bytes('some-voice/readme.md', [1, 2, 3]))
        ..add(ArchiveFile.bytes('some-voice/model.onnx', model))
        ..add(ArchiveFile.bytes('some-voice/tokens.txt', [7])),
    );
    packed = BZip2Encoder().encodeBytes(tar);
    pack = Pack('voice', 'some.tar.bz2', '${sha256.convert(packed)}', packed.length, const {
      'model.onnx': 'zh-model.onnx',
      'tokens.txt': 'zh-tokens.txt',
    });
    changes = 0;
    asked = [];
  });

  /// A connection that breaks off after [most] bytes.
  Packs packs({int? most, bool ranges = true}) => Packs(
    folder.path,
    MockClient.streaming((request, _) async {
      final range = request.headers['range'];
      asked.add(range);
      final from = range == null || !ranges ? 0 : int.parse(range.substring(6, range.length - 1));
      final rest = Uint8List.sublistView(packed, from);
      Stream<List<int>> pieces() async* {
        for (var at = 0; at < rest.length; at += 1000) {
          if (most != null && at >= most) throw http.ClientException('gone');
          yield Uint8List.sublistView(rest, at, min(rest.length, at + 1000));
        }
      }

      return http.StreamedResponse(pieces(), from == 0 ? 200 : 206);
    }),
    changed: () => changes++,
  );

  List<String> here() => [for (final x in folder.listSync()) x.path.split('/').last]..sort();

  test('a pack arrives, is unpacked under its own names, and can be removed', () async {
    final all = packs();
    expect(all.has(pack), isFalse);
    await all.fetch(pack);
    expect((all.problem(pack), all.busy, changes), (null, false, 1));
    expect(here(), ['zh-model.onnx', 'zh-tokens.txt']);
    expect(File('${folder.path}/zh-model.onnx').readAsBytesSync(), model);
    expect(File('${folder.path}/zh-tokens.txt').readAsBytesSync(), [7]);
    all.remove(pack);
    expect((all.has(pack), changes), (false, 2));
  });

  test('a broken connection loses nothing', () async {
    final all = packs(most: 20000);
    await all.fetch(pack);
    expect(all.problem(pack), contains('connection broke off'));
    expect((all.has(pack), changes), (false, 0));
    expect(here(), ['voice.download']);
    final again = packs();
    await again.fetch(pack);
    expect(asked, [null, 'bytes=20000-']);
    expect((again.has(pack), here().length), (true, 2));
  });

  test('a server that starts over is understood', () async {
    await packs(most: 20000).fetch(pack);
    final again = packs(ranges: false);
    await again.fetch(pack);
    expect(File('${folder.path}/zh-model.onnx').readAsBytesSync(), model);
  });

  test('a pause keeps what has arrived', () async {
    final all = packs();
    all.addListener(() {
      if ((all.progress(pack) ?? 0) > .3) all.stop();
    });
    await all.fetch(pack);
    expect((all.problem(pack), all.has(pack)), (null, false));
    expect(here(), ['voice.download']);
  });

  test('a file that is not the expected one is never installed', () async {
    packed = Uint8List.fromList(packed)..[packed.length ~/ 2] ^= 1;
    final all = packs();
    await all.fetch(pack);
    expect(all.problem(pack), contains('damaged'));
    expect(changes, 0);
    expect(here(), isEmpty);
  });

  test('what every language needs is known', () {
    for (final code in ['de', 'fr', 'ja', 'ar']) {
      expect(voicePackOf(code).key, 'voice');
    }
    expect((voicePackOf('zh').key, voicePackOf('sw').key), ('zh', 'sw'));
    expect((earsPackOf('de')?.key, earsPackOf('fr')), ('ears', null));
    expect(voicePackOf('zh').files.values, containsAll(smallVoices['zh']!));
  });

  test('until the voice is there, the phone reads aloud', () async {
    final own = DeviceVoice(folder.path);
    expect((own.speaks('de'), own.speaks('zh')), (false, false));
    final voice = QuickVoice(
      own,
      own.pace,
      (text, language, {required slow}) async => Uint8List(3),
      {'de'},
    );
    expect((voice.speaks('de'), voice.speaks('zh')), (true, false));
    expect(await voice.say('Hallo', 'de'), hasLength(3));
    expect((DeviceVoice.from(folder.path), DeviceEars.from(folder.path)), (null, null));
  });

  testWidgets('home offers the voice, and its page downloads it', (tester) async {
    final voice = _LaterVoice();
    final all = Packs(
      folder.path,
      MockClient((_) async => throw http.ClientException('offline')),
      changed: () => voice.here = true,
    );
    final session = phoneSession(
      Engine(
        store: Store(''),
        shelf: [germanA1],
        read: readCourseFile,
        http: MockClient((_) async => throw http.ClientException('offline')),
        keys: MemoryKeys(),
        voice: voice,
      ),
      all,
    );
    await openApp(tester, session);
    await session.join(name: 'Ada', goal: 'Travel', minutes: 10);
    await tester.pumpAndSettle();
    await press(tester, "Get Mara's voice");
    expect(find.text('Closer listening'), findsOneWidget);
    expect(find.text('Download, 129 MB'), findsOneWidget);
    await tester.runAsync(() => all.fetch(voicePackOf('de')));
    await tester.pumpAndSettle();
    expect(find.textContaining('connection broke off'), findsOneWidget);

    for (final name in voicePackOf('de').files.values) {
      File('${folder.path}/$name').createSync();
    }
    all.remove(earsPackOf('de')!); // Tells the screens to look again.
    await tester.pumpAndSettle();
    expect(find.text('On this phone.'), findsOneWidget);
    expect(find.text('Voice 1'), findsOneWidget);
    expect(session.voiceMissing, isFalse);
  });
}
