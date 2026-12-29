import 'dart:math';
import 'dart:typed_data';

import 'voice.dart' show readWav, toWav;

/// How a sentence goes up and down and how loud it is, one value for each fiftieth of a second.
class Melody {
  Melody._(this.pitch, this.loudness);

  /// In semitones above or below the speaker's own middle, so that a deep and a high voice can be
  /// laid over each other. Null where nothing is sung, such as in an "s" or a pause.
  final List<double?> pitch;

  /// From 0 to 1, where 1 is the loudest place of the sentence.
  final List<double> loudness;

  static const _step = 0.02, _low = 70.0, _high = 420.0;

  Duration get length => Duration(milliseconds: (pitch.length * _step * 1000).round());

  /// Null when this is no sound or nobody speaks in it.
  static Melody? of(Uint8List wav) {
    final sound = readWav(wav);
    if (sound == null) return null;
    // Everything up to 420 Hz survives at 8000 values a second, and it is much less work.
    final every = max(1, sound.rate ~/ 8000), rate = sound.rate / every;
    final x = Float64List(sound.samples.length ~/ every);
    for (var i = 0; i < x.length; i++) {
      var sum = 0.0;
      for (var k = 0; k < every; k++) {
        sum += sound.samples[i * every + k];
      }
      x[i] = sum / every;
    }
    final step = (rate * _step).round(), window = (rate * 0.04).round();
    final hertz = <double?>[], power = <double>[];
    final longest = (rate / _low).floor(), shortest = (rate / _high).ceil();
    for (var at = 0; at + window + longest < x.length; at += step) {
      var energy = 0.0;
      for (var i = at; i < at + window; i++) {
        energy += x[i] * x[i];
      }
      power.add(sqrt(energy / window));
      // The wave is laid over itself, moved by every length that a voice can have.
      final fit = List.filled(longest + 1, 0.0);
      var best = 0.0;
      for (var lag = shortest; lag <= longest; lag++) {
        var both = 0.0, other = 0.0;
        for (var i = at; i < at + window; i++) {
          both += x[i] * x[i + lag];
          other += x[i + lag] * x[i + lag];
        }
        fit[lag] = energy > 0 && other > 0 ? both / sqrt(energy * other) : 0;
        best = max(best, fit[lag]);
      }
      // Twice the length fits as well, so the first good one counts.
      double? found;
      if (best > 0.6) {
        for (var lag = shortest + 1; lag < longest; lag++) {
          if (fit[lag] > best * 0.9 && fit[lag] >= fit[lag - 1] && fit[lag] >= fit[lag + 1]) {
            found = rate / lag;
            break;
          }
        }
      }
      hertz.add(found);
    }
    if (power.isEmpty) return null;
    final loudest = power.reduce(max);
    if (loudest < 0.005) return null;
    bool speaks(int i) => power[i] > loudest * 0.06;
    final first = Iterable<int>.generate(power.length).firstWhere(speaks);
    final last = Iterable<int>.generate(power.length).lastWhere(speaks);
    final voiced = [
      for (var i = first; i <= last; i++)
        if (speaks(i)) ?hertz[i],
    ]..sort();
    if (voiced.length < 5) return null;
    final middle = voiced[voiced.length ~/ 2];
    double? tone(int i) {
      final h = speaks(i) ? hertz[i] : null;
      final tones = h == null ? null : 12 * log(h / middle) / ln2;
      return tones == null || tones.abs() > 14 ? null : tones; // a jump no voice makes
    }

    return Melody._(
      [for (var i = first; i <= last; i++) tone(i)],
      [for (var i = first; i <= last; i++) power[i] / loudest],
    );
  }
}

/// The same sentence in a busy street: a rumble that swells and fades, some ten decibels below
/// the voice.
Uint8List inTheStreet(Uint8List wav, {int seed = 7}) {
  final sound = readWav(wav);
  if (sound == null || sound.samples.isEmpty) return wav;
  final random = Random(seed);
  final (:samples, :rate) = sound;
  final voice = sqrt(samples.fold(0.0, (sum, x) => sum + x * x) / samples.length);
  final noise = Float64List(samples.length);
  var rumble = 0.0, hiss = 0.0, power = 0.0;
  for (var i = 0; i < noise.length; i++) {
    final white = random.nextDouble() * 2 - 1;
    rumble += (white - rumble) * min(1, 900 / rate);
    hiss += (white - hiss) * min(1, 9000 / rate);
    final t = i / rate;
    final swell = 1 + 0.5 * sin(t * 1.7) + 0.3 * sin(t * 4.1 + 1);
    noise[i] = (rumble * 6 + hiss) * swell;
    power += noise[i] * noise[i];
  }
  final level = voice * 0.33 / sqrt(power / noise.length);
  return toWav(
    Float32List.fromList([
      for (var i = 0; i < noise.length; i++) (samples[i] + noise[i] * level) * 0.85,
    ]),
    rate,
  );
}
