import 'dart:math';
import 'dart:typed_data';

import 'package:aditok/engine/melody.dart';
import 'package:aditok/engine/voice.dart' show readWav, toWav;
import 'package:flutter_test/flutter_test.dart';

/// A buzz like a voice that glides from one pitch to another.
Uint8List glide(double from, double to, {double seconds = 1, int rate = 16000}) {
  var turn = 0.0;
  return toWav(
    Float32List.fromList([
      for (var i = 0; i < seconds * rate; i++)
        () {
          turn += 2 * pi * (from + (to - from) * i / (seconds * rate)) / rate;
          return 0.3 * (sin(turn) + 0.5 * sin(2 * turn) + 0.3 * sin(3 * turn));
        }(),
    ]),
    rate,
  );
}

void main() {
  test('a voice that rises is drawn rising, however deep it is', () {
    for (final (low, rate) in [(90.0, 16000), (180.0, 44100)]) {
      final m = Melody.of(glide(low, low * 1.5, rate: rate))!;
      final tones = m.pitch.nonNulls.toList();
      // One and a half times as high is seven semitones.
      expect(tones.last - tones.first, closeTo(7, 1));
      expect(m.length.inMilliseconds, closeTo(1000, 80));
    }
  });

  test('silence and other files have no melody', () {
    expect(Melody.of(toWav(Float32List(16000), 16000)), isNull);
    expect(Melody.of(Uint8List(44)), isNull);
  });

  test('street noise keeps the length and stays below the voice', () {
    final voice = glide(150, 150), noisy = readWav(inTheStreet(voice))!;
    final plain = readWav(voice)!.samples;
    double power(Iterable<double> x) => x.fold(0.0, (sum, v) => sum + v * v);
    final off = noisy.samples.length - plain.length;
    expect(off, 2 * (noisy.rate ~/ 8));
    final rest = [
      for (var i = 0; i < plain.length; i++) noisy.samples[i + off ~/ 2] - plain[i] * 0.85,
    ];
    expect(10 * log(power(plain) / power(rest)) / ln10, inInclusiveRange(8, 14));
  });
}
