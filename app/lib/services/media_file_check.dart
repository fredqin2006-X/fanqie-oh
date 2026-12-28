import 'dart:io';
import 'dart:typed_data';

/// Checks container structure without loading the media payload or decoding it.
/// Used both before the user confirms and immediately before copying a file.
Future<String> checkedMediaExtension(File file, {required bool audio}) async {
  final input = await file.open();
  try {
    final length = await input.length();
    final bytes = await input.read(64);
    final h = String.fromCharCodes(bytes);
    if (h.length >= 12 && h.startsWith('ftyp', 4)) {
      await _checkMovie(input, length, audio ? 'soun' : 'vide');
      return audio ? 'm4a' : 'mp4';
    }
    if (!audio) throw const FormatException('无法识别视频格式');
    if (h.startsWith('OggS') &&
        length > 27 &&
        bytes[26] > 0 &&
        length > 27 + bytes[26]) {
      return 'ogg';
    }
    if (h.startsWith('fLaC') && length > 42 && bytes[4] & 127 == 0) {
      return 'flac';
    }
    if (length > 44 &&
        h.startsWith('RIFF') &&
        h.startsWith('WAVE', 8) &&
        ByteData.sublistView(bytes).getUint32(4, Endian.little) + 8 <= length) {
      return 'wav';
    }
    var frame = bytes;
    var offset = 0;
    if (h.startsWith('ID3')) {
      if (length < 10 || bytes.skip(6).take(4).any((b) => b >= 128)) {
        throw _invalid;
      }
      offset = 10 + bytes.skip(6).take(4).fold<int>(0, (n, b) => n * 128 + b);
      if (offset >= length) throw _invalid;
      await input.setPosition(offset);
      frame = await input.read(8);
    }
    if (frame.length >= 7 && frame[0] == 0xff) {
      if ((frame[1] & 0xf6) == 0xf0) {
        final frameSize =
            ((frame[3] & 3) << 11) | (frame[4] << 3) | (frame[5] >> 5);
        if (frameSize <= 7 || offset + frameSize > length) throw _invalid;
        return 'aac';
      }
      if ((frame[1] & 0xe6) == 0xe2 &&
          frame[2] >> 4 != 15 &&
          (frame[2] & 12) != 12 &&
          length - offset >= 24) {
        return 'mp3';
      }
    }
    throw const FormatException('无法识别音频格式');
  } finally {
    await input.close();
  }
}

const _invalid = FormatException('媒体文件不完整或格式损坏');

/// Skip over mdat by length, including files whose moov follows the payload.
/// Bound traversal to the known box hierarchy and reject truncated boxes.
Future<void> _checkMovie(
  RandomAccessFile file,
  int length,
  String track,
) async {
  var hasData = false;
  var hasTrack = false;
  const containers = ['moov', 'trak', 'mdia'];
  Future<void> scan(int pos, int end, int depth) async {
    while (pos < end) {
      if (end - pos < 8) throw _invalid;
      await file.setPosition(pos);
      final bytes = await file.read(16);
      if (bytes.length < 8) throw _invalid;
      final header = ByteData.sublistView(bytes);
      final kind = String.fromCharCodes(bytes, 4, 8);
      var size = header.getUint32(0);
      var start = pos + 8;
      if (size == 1) {
        if (bytes.length < 16) throw _invalid;
        size = header.getUint64(8);
        start += 8;
      } else if (size == 0) {
        size = end - pos;
      }
      if (size < start - pos || size > end - pos) throw _invalid;
      final next = pos + size;
      if (depth == 0 && kind == 'mdat' && next > start) hasData = true;
      if (depth < containers.length && kind == containers[depth]) {
        await scan(start, next, depth + 1);
      } else if (depth == containers.length &&
          kind == 'hdlr' &&
          next - start >= 12) {
        await file.setPosition(start + 8);
        if (String.fromCharCodes(await file.read(4)) == track) hasTrack = true;
      }
      pos = next;
    }
  }

  await scan(0, length, 0);
  if (!hasData || !hasTrack) throw _invalid;
}
