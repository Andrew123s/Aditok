import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as so;

import 'swahili.dart';

/// How many speakers there are to choose from. The small voices and those of a phone have one.
const speakers = 10;

/// Reads aloud. Languages are given as codes such as "de".
abstract interface class Voice {
  bool speaks(String language);

  /// The sentence as a WAV file.
  Future<Uint8List> say(String text, String language, {bool slow = false, int speaker = 1});
}

/// Writes down what was said without a language model that would repair the grammar.
abstract interface class Ears {
  /// False while its model has not been downloaded.
  bool get ready;

  /// Loads what is needed ahead of the first recording.
  void warm();

  /// Null if this is not a plain WAV file.
  Future<String?> hear(Uint8List wav);
}

const voiceFiles = [
  'duration_predictor.int8.onnx',
  'text_encoder.int8.onnx',
  'vector_estimator.int8.onnx',
  'vocoder.int8.onnx',
  'tts.json',
  'unicode_indexer.bin',
  'voice.bin',
];

/// Languages with a small voice of their own. It is quick on every device.
const smallVoices = {
  'zh': [
    'zh-model.onnx',
    'zh-tokens.txt',
    'zh-lexicon.txt',
    'zh-phone.fst',
    'zh-date.fst',
    'zh-number.fst',
  ],
  'sw': ['sw-model.onnx', 'sw-tokens.txt'],
};
const earFiles = ['model.int8.onnx', 'tokens.txt'];

bool allThere(String folder, Iterable<String> names) =>
    names.every((name) => File('$folder/$name').existsSync());

/// Mara's own voice where the device is quick enough for it, and otherwise the voice that the
/// device came with. It sounds plainer, but it answers at once.
class QuickVoice implements Voice {
  QuickVoice(this._own, this._pace, this._system, [this._installed = const {}]) {
    _choice.ignore(); // Starts it, so that the answer is there before the first sentence.
  }

  /// Above this, a sentence takes longer than a pause in a conversation may.
  static const _slowest = 0.6;
  static const _wait = Duration(milliseconds: 1500);

  final Voice _own;

  /// Seconds of work for one second of speech.
  final Future<double> _pace;

  /// Null when the device has no voice for the language.
  final Future<Uint8List?> Function(String text, String language, {required bool slow}) _system;

  /// The languages that the device has a voice of its own for.
  final Set<String> _installed;
  bool? _quick;
  late final Future<bool> _choice = _pace.then(
    (pace) => _quick = pace <= _slowest,
    onError: (_) => _quick = false,
  );

  @override
  bool speaks(String language) => _own.speaks(language) || _installed.contains(language);

  @override
  Future<Uint8List> say(String text, String language, {bool slow = false, int speaker = 1}) async {
    if (!_own.speaks(language)) {
      return await _system(text, language, slow: slow) ?? (throw StateError('no voice'));
    }
    if (smallVoices.containsKey(language)) {
      return _own.say(text, language, slow: slow, speaker: speaker);
    }
    final quick = _quick ?? await _choice.timeout(_wait, onTimeout: () => false);
    return (quick ? null : await _system(text, language, slow: slow)) ??
        await _own.say(text, language, slow: slow, speaker: speaker);
  }
}

/// Supertonic 3 on this device, with the same speaker and pace as on the server, and beside it the
/// small voices for the languages it cannot speak.
class DeviceVoice implements Voice {
  DeviceVoice(this._folder) {
    look();
  }

  /// Null when the voice is not in this folder. Otherwise it starts to load.
  static DeviceVoice? from(String? folder) =>
      folder != null && allThere(folder, voiceFiles) ? DeviceVoice(folder) : null;

  final String _folder;
  _Worker? _worker;
  final _small = <String, _Worker>{};

  /// Finds out which voices are in the folder now. On a phone they come and go.
  void look() {
    final here = allThere(_folder, voiceFiles);
    if (!here) {
      _worker = null;
    } else if (_worker == null) {
      final worker = _worker = _Worker(_speaker, _folder)..warm();
      if (!_pace.isCompleted) _pace.complete(_measure(worker));
    }
    for (final MapEntry(key: language, value: files) in smallVoices.entries) {
      if (allThere(_folder, files)) {
        _small[language] ??= _Worker(language == 'zh' ? _chinese : _swahili, _folder);
      } else {
        _small.remove(language);
      }
    }
  }

  static const _kept = 40;

  /// What Supertonic 3 can say of the languages taught here.
  static const _spoken = {
    'en', 'de', 'fr', 'es', 'cs', 'it', 'pt', 'nl', 'ja', 'ko', 'ar', 'ru', 'tr', 'hi', //
  };

  /// Seconds of work for one second of speech, once the voice is loaded.
  Future<double> get pace => _pace.future;
  final _pace = Completer<double>();

  static Future<double> _measure(_Worker worker) async {
    await worker.ask(null);
    final clock = Stopwatch()..start();
    final sound = await worker.ask(('Guten Tag, ich bin Mara.', 'de', false, 1)) as Uint8List;
    final seconds = clock.elapsedMilliseconds / 1000;
    final rate = ByteData.sublistView(sound).getUint32(28, Endian.little);
    return seconds / ((sound.length - 44) / rate);
  }

  final _said = <(String, String, bool, int), Future<Uint8List>>{};

  @override
  bool speaks(String language) =>
      _small.containsKey(language) || _worker != null && _spoken.contains(language);

  @override
  Future<Uint8List> say(String text, String language, {bool slow = false, int speaker = 1}) {
    final key = (text, language, slow, speaker);
    final known =
        _said.remove(key) ?? (_small[language] ?? _worker!).ask(key).then((x) => x! as Uint8List);
    _said[key] = known;
    if (_said.length > _kept) _said.remove(_said.keys.first);
    return known;
  }

  static Object? Function(Object?) _speaker(String folder) {
    so.initBindings();
    String at(int n) => '$folder/${voiceFiles[n]}';
    final model = so.OfflineTts(
      so.OfflineTtsConfig(
        model: so.OfflineTtsModelConfig(
          supertonic: so.OfflineTtsSupertonicModelConfig(
            durationPredictor: at(0),
            textEncoder: at(1),
            vectorEstimator: at(2),
            vocoder: at(3),
            ttsJson: at(4),
            unicodeIndexer: at(5),
            voiceStyle: at(6),
          ),
          numThreads: _threads,
        ),
      ),
    );
    return (asked) {
      final (text, language, slow, speaker) = asked! as (String, String, bool, int);
      final audio = model.generateWithConfig(
        text: text,
        config: so.OfflineTtsGenerationConfig(
          sid: speaker,
          numSteps: 5,
          speed: slow ? 0.7 : 0.95,
          extra: {'lang': language},
        ),
      );
      return _wav(audio);
    };
  }
}

so.OfflineTts _piper(String folder, String language, {String lexicon = '', String rules = ''}) =>
    so.OfflineTts(
      so.OfflineTtsConfig(
        model: so.OfflineTtsModelConfig(
          vits: so.OfflineTtsVitsModelConfig(
            model: '$folder/$language-model.onnx',
            tokens: '$folder/$language-tokens.txt',
            lexicon: lexicon,
          ),
          numThreads: _threads,
        ),
        ruleFsts: rules,
      ),
    );

Uint8List _wav(so.GeneratedAudio audio) => audio.sampleRate == 0 || audio.samples.isEmpty
    ? throw StateError('no sound')
    : toWav(audio.samples, audio.sampleRate);

Object? Function(Object?) _chinese(String folder) {
  so.initBindings();
  final model = _piper(
    folder,
    'zh',
    lexicon: '$folder/zh-lexicon.txt',
    rules: [
      for (final x in const ['phone', 'date', 'number']) '$folder/zh-$x.fst',
    ].join(','),
  );
  return (asked) {
    final (text, _, slow, _) = asked! as (String, String, bool, int);
    return _wav(model.generate(text: text, speed: slow ? 0.7 : 0.95));
  };
}

Object? Function(Object?) _swahili(String folder) {
  so.initBindings();
  final model = _piper(folder, 'sw');
  return (asked) {
    final (text, _, slow, _) = asked! as (String, String, bool, int);
    return _wav(
      model.generateWithConfig(
        text: text,
        config: so.OfflineTtsGenerationConfig(
          speed: slow ? 0.7 : 0.95,
          phonemeCodepoints: [
            for (final m in RegExp(r'[^.!?]+[.!?]*').allMatches(swahiliSounds(text)))
              m[0]!.trim().runes.toList(),
          ],
        ),
      ),
    );
  };
}

/// NVIDIA's German FastConformer on this device.
class DeviceEars implements Ears {
  DeviceEars(this._folder) {
    look();
  }

  static DeviceEars? from(String? folder) =>
      folder != null && allThere(folder, earFiles) ? DeviceEars(folder) : null;

  final String _folder;
  _Worker? _worker;

  /// Finds out whether the model is in the folder now.
  void look() =>
      _worker = allThere(_folder, earFiles) ? _worker ?? _Worker(_listener, _folder) : null;

  @override
  bool get ready => _worker != null;

  @override
  void warm() => _worker?.warm();

  @override
  Future<String?> hear(Uint8List wav) async {
    try {
      return await _worker?.ask(wav) as String?;
    } on StateError {
      return null; // The hosted listeners are still there.
    }
  }

  static Object? Function(Object?) _listener(String folder) {
    so.initBindings();
    final model = so.OfflineRecognizer(
      so.OfflineRecognizerConfig(
        model: so.OfflineModelConfig(
          nemoCtc: so.OfflineNemoEncDecCtcModelConfig(model: '$folder/${earFiles[0]}'),
          tokens: '$folder/${earFiles[1]}',
          numThreads: _threads,
          debug: false,
        ),
      ),
    );
    return (wav) {
      final sound = readWav(wav! as Uint8List);
      if (sound == null) return null;
      final stream = model.createStream();
      stream.acceptWaveform(samples: sound.samples, sampleRate: sound.rate);
      model.decode(stream);
      final text = model.getResult(stream).text.trim();
      stream.free();
      return text;
    };
  }
}

final _threads = _fastCores();

/// Phones mix fast and slow cores, and one slow core holds up all the others.
int _fastCores() {
  final speeds = <int>[];
  try {
    for (var n = 0; n < Platform.numberOfProcessors; n++) {
      final file = File('/sys/devices/system/cpu/cpu$n/cpufreq/cpuinfo_max_freq');
      speeds.add(int.parse(file.readAsStringSync().trim()));
    }
  } on Exception {
    speeds.clear(); // Not every system tells.
  }
  final fast = speeds.isEmpty ? 0 : speeds.where((s) => s > speeds.reduce(min)).length;
  return min(4, max(2, fast == 0 ? Platform.numberOfProcessors ~/ 2 : fast));
}

/// Runs a model beside the screens, so that they never stand still. It can be loaded before
/// the first request.
class _Worker {
  _Worker(this._load, this._folder);

  final Object? Function(Object?) Function(String folder) _load;
  final String _folder;
  late final Future<SendPort> _port = _start();

  Future<SendPort> _start() async {
    final ready = ReceivePort();
    await Isolate.spawn(_run, (ready.sendPort, _load, _folder));
    return await ready.first as SendPort;
  }

  void warm() => unawaited(ask(null).then((_) {}, onError: (_) {}));

  Future<Object?> ask(Object? what) async {
    final answer = ReceivePort();
    (await _port).send((answer.sendPort, what));
    final (:ok, :value) = await answer.first as ({bool ok, Object? value});
    return ok ? value : throw StateError('$value');
  }

  static Future<void> _run(
    (SendPort, Object? Function(Object?) Function(String), String) given,
  ) async {
    final (ready, load, folder) = given;
    final requests = ReceivePort();
    ready.send(requests.sendPort);
    Object? Function(Object?)? work;
    await for (final (SendPort, Object?) request in requests.cast()) {
      final (answer, what) = request;
      try {
        work ??= load(folder);
        answer.send((ok: true, value: what == null ? null : work(what)));
        // Whatever goes wrong in here belongs to the one who asked.
        // ignore: avoid_catches_without_on_clauses
      } catch (error) {
        answer.send((ok: false, value: '$error'));
      }
    }
  }
}

/// With a short silence at both ends, because some devices swallow the start of a sound.
Uint8List toWav(Float32List samples, int rate) {
  final quiet = rate ~/ 8, count = samples.length + 2 * quiet;
  final out = ByteData(44 + count * 2);
  void word(int at, String text) {
    for (var i = 0; i < 4; i++) {
      out.setUint8(at + i, text.codeUnitAt(i));
    }
  }

  word(0, 'RIFF');
  out.setUint32(4, 36 + count * 2, Endian.little);
  word(8, 'WAVE');
  word(12, 'fmt ');
  out
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 1, Endian.little)
    ..setUint16(22, 1, Endian.little)
    ..setUint32(24, rate, Endian.little)
    ..setUint32(28, rate * 2, Endian.little)
    ..setUint16(32, 2, Endian.little)
    ..setUint16(34, 16, Endian.little);
  word(36, 'data');
  out.setUint32(40, count * 2, Endian.little);
  for (var i = 0; i < samples.length; i++) {
    final value = (samples[i].clamp(-1.0, 1.0) * 32767).toInt();
    out.setInt16(44 + (quiet + i) * 2, value, Endian.little);
  }
  return out.buffer.asUint8List();
}

/// The first channel of a 16-bit WAV file.
({Float32List samples, int rate})? readWav(Uint8List wav) {
  if (wav.length < 12) return null;
  final data = ByteData.sublistView(wav);
  String word(int at) => String.fromCharCodes(wav, at, at + 4);
  if (word(0) != 'RIFF' || word(8) != 'WAVE') return null;
  int? channels, rate;
  for (var at = 12; at + 8 <= wav.length;) {
    final size = data.getUint32(at + 4, Endian.little), start = at + 8;
    if (word(at) == 'fmt ' && start + 16 <= wav.length) {
      if (data.getUint16(start + 14, Endian.little) != 16) return null;
      channels = data.getUint16(start + 2, Endian.little);
      rate = data.getUint32(start + 4, Endian.little);
    } else if (word(at) == 'data' && channels != null && channels > 0) {
      // A recorder that was cut off leaves the length wrong, so the end of the file counts too.
      final end = min(start + size, wav.length), frame = channels * 2;
      final samples = Float32List((end - start) ~/ frame);
      for (var i = 0; i < samples.length; i++) {
        samples[i] = data.getInt16(start + i * frame, Endian.little) / 32768;
      }
      return (samples: samples, rate: rate!);
    }
    at = start + size + size % 2;
  }
  return null;
}
