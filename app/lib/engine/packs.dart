import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'voice.dart' show allThere, earFiles, smallVoices, voiceFiles;

/// Speech models that a phone downloads when its learner needs them.
class Pack {
  const Pack(this.key, this._path, this._sum, this.bytes, this.files);

  final String key, _path, _sum;

  /// How much there is to download.
  final int bytes;

  /// The files that count, by their names in the download, and what the app calls them.
  final Map<String, String> files;

  Uri get source => Uri.parse('https://github.com/k2-fsa/sherpa-onnx/releases/download/$_path');
}

/// The same downloads as in `aditok/voice.py`, which installs them all on a computer.
final _mara = Pack(
  'voice',
  'tts-models/sherpa-onnx-supertonic-3-tts-int8-2026-05-11.tar.bz2',
  '82fa96f91c4ef8abaae3a14a3f4153facf88bed821d1f7331cec2700f432c427',
  128774318,
  {for (final name in voiceFiles) name: name, 'LICENSE': 'LICENSE'},
);
final _ears = Pack(
  'ears',
  'asr-models/sherpa-onnx-nemo-stt_de_fastconformer_hybrid_large_pc-int8.tar.bz2',
  '600de1bd1d27a3e564805e8808ebd2487b949ce14a9e2ecf10aad41527597f6d',
  104563862,
  {for (final name in earFiles) name: name},
);
final _small = {
  'zh': Pack(
    'zh',
    'tts-models/vits-piper-zh_CN-chaowen-medium-int8.tar.bz2',
    'f5f7c8628427fbb259ea4b7ec1a9a822a0c04e3f267071f0abfa0610371d9e0c',
    14011298,
    _named('zh', 'zh_CN-chaowen-medium.onnx'),
  ),
  'sw': Pack(
    'sw',
    'tts-models/vits-piper-sw_CD-lanfrica-medium-int8.tar.bz2',
    'eee0eda5a850e21169ebd79105a914d95d4aa34cccc49b417f071f05a0e2fa45',
    21082704,
    _named('sw', 'sw_CD-lanfrica-medium.onnx'),
  ),
};

Map<String, String> _named(String language, String model) => {
  for (final name in smallVoices[language]!)
    name == '$language-model.onnx' ? model : name.substring(3): name,
};

Pack voicePackOf(String language) => _small[language] ?? _mara;

/// Only German has a second pair of ears so far.
Pack? earsPackOf(String language) => language == 'de' ? _ears : null;

/// The speech models on this phone, and the one that is on its way.
class Packs extends ChangeNotifier {
  Packs(this.folder, this._internet, {required this._changed});

  final String folder;
  final http.Client _internet;

  /// Called when models have come or gone.
  final void Function() _changed;

  Pack? _now;
  String? _problem, _problemOf;
  double _done = 0;
  bool _stopped = false;

  /// Everything has arrived, and it is being checked and unpacked.
  bool unpacking = false;

  static const _patience = Duration(seconds: 30);

  bool has(Pack pack) => allThere(folder, pack.files.values);

  /// How much of it has arrived, from 0 to 1. Null when it is not on its way.
  double? progress(Pack pack) => _now == pack ? _done : null;

  /// Only one comes at a time.
  bool get busy => _now != null;

  /// What went wrong the last time, in words for the learner.
  String? problem(Pack pack) => _problemOf == pack.key ? _problem : null;

  /// What has already arrived stays, so the next try goes on from there.
  void stop() => _stopped = true;

  void remove(Pack pack) {
    for (final name in pack.files.values) {
      final file = File('$folder/$name');
      if (file.existsSync()) file.deleteSync();
    }
    _changed();
    notifyListeners();
  }

  Future<void> fetch(Pack pack) async {
    if (busy) return;
    _now = pack;
    _problem = null;
    _problemOf = pack.key;
    _done = 0;
    _stopped = unpacking = false;
    notifyListeners();
    final part = File('$folder/${pack.key}.download');
    try {
      await Directory(folder).create(recursive: true);
      if (await _download(pack, part)) {
        _done = 1;
        unpacking = true;
        notifyListeners();
        final (path, sum, names, target) = (part.path, pack._sum, pack.files, folder);
        final whole = await Isolate.run(() => _unpack(path, sum, names, target));
        await part.delete();
        if (whole) {
          _changed();
        } else {
          _problem = 'The download was damaged. Please start it again.';
        }
      }
    } on FileSystemException {
      _problem =
          'There is not enough free space on this phone. Free some space, then go on from here.';
    } on Exception catch (error) {
      debugPrint('$error');
      _problem = 'The connection broke off. What has arrived is kept, so you can go on from here.';
    } finally {
      _now = null;
      unpacking = false;
      notifyListeners();
    }
  }

  /// False when the learner stopped it.
  Future<bool> _download(Pack pack, File part) async {
    var here = await part.exists() ? await part.length() : 0;
    if (here == pack.bytes) return true;
    final request = http.Request('GET', pack.source);
    if (here > 0) request.headers['range'] = 'bytes=$here-';
    final reply = await _internet.send(request).timeout(_patience);
    if (reply.statusCode != 200 && reply.statusCode != 206) {
      throw http.ClientException('status ${reply.statusCode}', pack.source);
    }
    // 200 means that the server sends all of it again.
    if (reply.statusCode == 200) here = 0;
    final file = await part.open(mode: here == 0 ? FileMode.write : FileMode.append);
    try {
      await for (final piece in reply.stream.timeout(_patience)) {
        await file.writeFrom(piece);
        here += piece.length;
        final done = min(1.0, here / pack.bytes);
        if ((done * 100).floor() != (_done * 100).floor()) {
          _done = done;
          notifyListeners();
        }
        if (_stopped) return false;
      }
    } finally {
      await file.close();
    }
    if (here < pack.bytes) throw http.ClientException('incomplete', pack.source);
    return true;
  }

  /// False when it is not the expected file. Then nothing is installed.
  static Future<bool> _unpack(
    String path,
    String sum,
    Map<String, String> names,
    String folder,
  ) async {
    if ('${await sha256.bind(File(path).openRead()).first}' != sum) return false;
    final from = InputFileStream(path);
    final files = _Untar(names, folder);
    try {
      BZip2Decoder().decodeStream(from, files);
    } finally {
      from.closeSync();
      files.closeSync();
    }
    if (!allThere(folder, [for (final name in names.values) '$name.part'])) return false;
    // Under their own names only when all of them are whole.
    for (final name in names.values) {
      File('$folder/$name.part').renameSync('$folder/$name');
    }
    return true;
  }
}

/// Takes a tar archive as it comes and writes some of its files, so that the archive itself never
/// needs space on the phone.
class _Untar extends OutputStream {
  _Untar(this._names, this._folder) : super(byteOrder: ByteOrder.littleEndian);

  static const _block = 512;

  final Map<String, String> _names;
  final String _folder;
  final _head = Uint8List(_block);
  int _headFilled = 0, _left = 0, _padding = 0;
  RandomAccessFile? _file;
  final _few = Uint8List(1 << 16);
  int _fewFilled = 0;

  @override
  int length = 0;

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    flush();
    _take(bytes, length ?? bytes.length);
  }

  void _take(List<int> bytes, int end) {
    length += end;
    for (var at = 0; at < end;) {
      final int took;
      if (_left > 0) {
        took = min(_left, end - at);
        _file?.writeFromSync(bytes, at, at + took);
        if ((_left -= took) == 0) _close();
      } else if (_padding > 0) {
        took = min(_padding, end - at);
        _padding -= took;
      } else {
        took = min(_block - _headFilled, end - at);
        _head.setRange(_headFilled, _headFilled + took, bytes, at);
        if ((_headFilled += took) == _block) _begin();
      }
      at += took;
    }
  }

  void _begin() {
    _headFilled = 0;
    if (_head.every((b) => b == 0)) return; // Empty blocks mark the end.
    String text(int from, int most) =>
        String.fromCharCodes(_head.skip(from).take(most).takeWhile((b) => b != 0)).trim();
    _left = int.parse(text(124, 12), radix: 8);
    _padding = -_left % _block;
    final name = _names[text(0, 100).split('/').last];
    if (name != null && _left > 0) {
      _file = File('$_folder/$name.part').openSync(mode: FileMode.write);
    }
  }

  void _close() {
    _file?.closeSync();
    _file = null;
  }

  /// Single bytes are collected, because each write to a file takes its time.
  @override
  void writeByte(int value) {
    _few[_fewFilled++] = value;
    if (_fewFilled == _few.length) flush();
  }

  @override
  void writeStream(InputStream stream) => writeBytes(stream.toUint8List());

  @override
  void flush() {
    final end = _fewFilled;
    _fewFilled = 0;
    if (end > 0) _take(_few, end);
  }

  @override
  Uint8List subset(int start, [int? end]) => throw UnsupportedError('nothing is kept');

  @override
  void clear() {}

  @override
  void closeSync() {
    flush();
    _close();
  }
}
