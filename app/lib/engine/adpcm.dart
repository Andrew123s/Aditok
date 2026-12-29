import 'dart:math';
import 'dart:typed_data';

/// Makes recordings a quarter as large, and back: WAV with IMA ADPCM, four bits for each sample.
///
/// Every player on Windows and most others open such a file, and neither phone nor computer needs
/// a codec for it, so both sides always understand each other.
const _block = 256, _samples = (_block - 4) * 2 + 1, _head = 60;

const _indexes = [-1, -1, -1, -1, 2, 4, 6, 8];

/// The 89 step sizes of the IMA standard.
const _steps = [
  7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, //
  73, 80, 88, 97, 107, 118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449,
  494, 544, 598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272,
  2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442,
  11487, 12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767,
];

class _Coder {
  int value = 0, index = 0;

  int encode(int sample) {
    var rest = sample - value, step = _steps[index], code = 0;
    if (rest < 0) {
      code = 8;
      rest = -rest;
    }
    for (final bit in const [4, 2, 1]) {
      if (rest >= step) {
        code |= bit;
        rest -= step;
      }
      step >>= 1;
    }
    decode(code);
    return code;
  }

  int decode(int code) {
    final step = _steps[index];
    var change = step >> 3;
    if (code & 4 != 0) change += step;
    if (code & 2 != 0) change += step >> 1;
    if (code & 1 != 0) change += step >> 2;
    value = (code & 8 != 0 ? value - change : value + change).clamp(-32768, 32767);
    index = (index + _indexes[code & 7]).clamp(0, _steps.length - 1);
    return value;
  }
}

/// The parts of a WAV file. Null if it is none.
({int format, int channels, int rate, int bits, int block, Uint8List data})? _open(Uint8List wav) {
  if (wav.length < 12) return null;
  final all = ByteData.sublistView(wav);
  String word(int at) => String.fromCharCodes(wav, at, at + 4);
  if (word(0) != 'RIFF' || word(8) != 'WAVE') return null;
  int? shape;
  for (var at = 12; at + 8 <= wav.length;) {
    final size = all.getUint32(at + 4, Endian.little), begin = at + 8;
    if (word(at) == 'fmt ' && size >= 16 && begin + 16 <= wav.length) shape = begin;
    if (word(at) == 'data' && shape != null) {
      return (
        format: all.getUint16(shape, Endian.little),
        channels: all.getUint16(shape + 2, Endian.little),
        rate: all.getUint32(shape + 4, Endian.little),
        block: all.getUint16(shape + 12, Endian.little),
        bits: all.getUint16(shape + 14, Endian.little),
        // A recorder that was cut off may not have written the size.
        data: Uint8List.sublistView(wav, begin, min(wav.length, begin + size)),
      );
    }
    at = begin + size + (size & 1);
  }
  return null;
}

void _word(ByteData file, int at, String text) {
  for (var n = 0; n < 4; n++) {
    file.setUint8(at + n, text.codeUnitAt(n));
  }
}

/// A recording with 16 bits a sample and one channel, made small. Null if it is something else.
Uint8List? pack(Uint8List wav) {
  final open = _open(wav);
  if (open == null || open.format == 0x11 || open.channels != 1 || open.bits != 16) return null;
  final sound = ByteData.sublistView(open.data);
  final count = open.data.length ~/ 2, blocks = (count / _samples).ceil();
  if (count == 0) return null;
  int sample(int n) => n < count ? sound.getInt16(n * 2, Endian.little) : 0;
  final bytes = Uint8List(_head + blocks * _block), file = ByteData.sublistView(bytes);
  _word(file, 0, 'RIFF');
  _word(file, 8, 'WAVE');
  _word(file, 12, 'fmt ');
  _word(file, 40, 'fact');
  _word(file, 52, 'data');
  file
    ..setUint32(4, bytes.length - 8, Endian.little)
    ..setUint32(16, 20, Endian.little)
    ..setUint16(20, 0x11, Endian.little)
    ..setUint16(22, 1, Endian.little)
    ..setUint32(24, open.rate, Endian.little)
    ..setUint32(28, open.rate * _block ~/ _samples, Endian.little)
    ..setUint16(32, _block, Endian.little)
    ..setUint16(34, 4, Endian.little)
    ..setUint16(36, 2, Endian.little)
    ..setUint16(38, _samples, Endian.little)
    ..setUint32(44, 4, Endian.little)
    ..setUint32(48, count, Endian.little)
    ..setUint32(56, blocks * _block, Endian.little);
  final coder = _Coder();
  for (var b = 0; b < blocks; b++) {
    final at = _head + b * _block, from = b * _samples;
    coder.value = sample(from);
    file
      ..setInt16(at, coder.value, Endian.little)
      ..setUint8(at + 2, coder.index);
    for (var n = 0; n < _samples - 1; n += 2) {
      final low = coder.encode(sample(from + 1 + n)), high = coder.encode(sample(from + 2 + n));
      bytes[at + 4 + n ~/ 2] = low | high << 4;
    }
  }
  return bytes;
}

/// A WAV file with [count] samples of 16 bits, from byte 44 on. All of them are zero.
Uint8List silence(int count, int rate) {
  final bytes = Uint8List(44 + count * 2), file = ByteData.sublistView(bytes);
  _word(file, 0, 'RIFF');
  _word(file, 8, 'WAVE');
  _word(file, 12, 'fmt ');
  _word(file, 36, 'data');
  file
    ..setUint32(4, bytes.length - 8, Endian.little)
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 1, Endian.little)
    ..setUint16(22, 1, Endian.little)
    ..setUint32(24, rate, Endian.little)
    ..setUint32(28, rate * 2, Endian.little)
    ..setUint16(32, 2, Endian.little)
    ..setUint16(34, 16, Endian.little)
    ..setUint32(40, count * 2, Endian.little);
  return bytes;
}

/// Two soft tones, for a call that comes in.
Uint8List chime() {
  const rate = 16000, each = rate ~/ 2;
  final bytes = silence(each * 2, rate), file = ByteData.sublistView(bytes);
  for (var n = 0; n < each * 2; n++) {
    final t = n % each, tone = n < each ? 659.26 : 523.25;
    final loud = 9000 * min(1, t / 160) * (1 - t / each);
    file.setInt16(44 + n * 2, (loud * sin(2 * pi * tone * t / rate)).round(), Endian.little);
  }
  return bytes;
}

/// What [pack] made, as a recording that every player takes. Null if it is something else, because
/// it comes from somebody else's device.
Uint8List? unpack(Uint8List small) {
  final open = _open(small);
  if (open == null || open.format != 0x11 || open.channels != 1) return null;
  if (open.block != _block || open.rate < 8000 || open.rate > 48000) return null;
  final blocks = open.data.length ~/ _block;
  if (blocks == 0) return null;
  final bytes = silence(blocks * _samples, open.rate), file = ByteData.sublistView(bytes);
  final data = ByteData.sublistView(open.data), coder = _Coder();
  var to = 44;
  void put(int value) {
    file.setInt16(to, value, Endian.little);
    to += 2;
  }

  for (var b = 0; b < blocks; b++) {
    final at = b * _block;
    coder
      ..value = data.getInt16(at, Endian.little)
      ..index = data.getUint8(at + 2).clamp(0, _steps.length - 1);
    put(coder.value);
    for (var n = 4; n < _block; n++) {
      final two = data.getUint8(at + n);
      put(coder.decode(two & 15));
      put(coder.decode(two >> 4));
    }
  }
  return bytes;
}
