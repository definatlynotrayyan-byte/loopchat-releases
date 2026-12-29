import 'dart:convert';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';

class ServerBrandImage {
  final Uint8List bytes;
  ServerBrandImage._(this.bytes);
  factory ServerBrandImage(Uint8List bytes, String kind) =>
      ServerBrandImage.fromJson({
        'data': base64Encode(bytes),
        'sha256': sha256.convert(bytes).toString(),
      }, kind);
  Map<String, dynamic> toJson() => {
    'data': base64Encode(bytes),
    'sha256': sha256.convert(bytes).toString(),
  };
  factory ServerBrandImage.fromJson(dynamic value, String kind) {
    if (!['icon', 'banner'].contains(kind) ||
        value is! Map ||
        value.length != 2 ||
        value['data'] is! String ||
        value['data'].length > (kind == 'icon' ? 22000 : 43700) ||
        value['sha256'] is! String) {
      throw const FormatException('Invalid server image');
    }
    final bytes = base64Decode(value['data']);
    if (bytes.length < 33 ||
        bytes.length > (kind == 'icon' ? 16384 : 32768) ||
        base64Encode(bytes) != value['data'] ||
        !const [
          137,
          80,
          78,
          71,
          13,
          10,
          26,
          10,
        ].asMap().entries.every((e) => bytes[e.key] == e.value) ||
        ascii.decode(bytes.sublist(12, 16), allowInvalid: true) != 'IHDR' ||
        sha256.convert(bytes).toString() != value['sha256']) {
      throw const FormatException('Invalid server image');
    }
    final data = ByteData.sublistView(bytes),
        width = data.getUint32(16),
        height = data.getUint32(20);
    if (width < 1 ||
        height < 1 ||
        kind == 'icon' && (width > 128 || height > 128 || width != height) ||
        kind == 'banner' &&
            (width > 512 || height > 128 || width != height * 4)) {
      throw const FormatException('Invalid server image dimensions');
    }
    return ServerBrandImage._(bytes.asUnmodifiableView());
  }
}

class ServerBrandAnimation {
  final Uint8List bytes;
  ServerBrandAnimation._(this.bytes);
  factory ServerBrandAnimation(Uint8List bytes, String kind) =>
      ServerBrandAnimation.fromJson({
        'data': base64Encode(bytes),
        'sha256': sha256.convert(bytes).toString(),
      }, kind);
  Map<String, dynamic> toJson() => {
    'data': base64Encode(bytes),
    'sha256': sha256.convert(bytes).toString(),
  };
  factory ServerBrandAnimation.fromJson(dynamic value, String kind) {
    if (value is! Map ||
        value.length != 2 ||
        value['data'] is! String ||
        value['data'].length > 21848 ||
        !['icon', 'banner'].contains(kind)) {
      throw const FormatException('Invalid server animation');
    }
    final bytes = base64Decode(value['data']);
    _validateAnimation(bytes);
    final view = ByteData.sublistView(bytes),
        w = view.getUint16(6, Endian.little),
        h = view.getUint16(8, Endian.little);
    if (base64Encode(bytes) != value['data'] ||
        sha256.convert(bytes).toString() != value['sha256'] ||
        (kind == 'icon' ? w != h : w != h * 4)) {
      throw const FormatException('Invalid server animation');
    }
    return ServerBrandAnimation._(bytes.asUnmodifiableView());
  }
}

void _validateAnimation(Uint8List b) {
  Never invalid() => throw const FormatException(
    'Use a compact animation of up to 24 frames and 4 seconds.',
  );
  if (b.length < 24 ||
      b.length > 16384 ||
      ![
        'GIF87a',
        'GIF89a',
      ].contains(ascii.decode(b.sublist(0, 6), allowInvalid: true))) {
    invalid();
  }
  int u16(int i) => b[i] | b[i + 1] << 8;
  final w = u16(6), h = u16(8);
  if (w < 1 || h < 1 || w > 64 || h > 64) invalid();
  var offset = 13 + ((b[10] & 128) != 0 ? 3 * (1 << ((b[10] & 7) + 1)) : 0),
      frames = 0,
      duration = 0;
  int? delay;
  int blocks() {
    var total = 0;
    while (offset < b.length) {
      final n = b[offset++];
      if (n == 0) return total;
      if (offset + n > b.length) invalid();
      total += n;
      offset += n;
    }
    invalid();
  }

  while (offset < b.length) {
    final type = b[offset++];
    if (type == 59 && frames >= 2 && delay == null && offset == b.length) {
      return;
    }
    if (type == 33 && offset < b.length) {
      final label = b[offset++];
      if (label == 249) {
        if (delay != null ||
            offset + 6 > b.length ||
            b[offset] != 4 ||
            b[offset + 5] != 0) {
          invalid();
        }
        delay = u16(offset + 2);
        duration += delay;
        if (delay < 2 || delay > 100 || duration > 400) invalid();
        offset += 6;
      } else if (label == 255) {
        if (offset + 17 > b.length ||
            b[offset] != 11 ||
            ascii.decode(
                  b.sublist(offset + 1, offset + 12),
                  allowInvalid: true,
                ) !=
                'NETSCAPE2.0' ||
            b[offset + 12] != 3 ||
            b[offset + 13] != 1 ||
            b[offset + 16] != 0) {
          invalid();
        }
        offset += 17;
      } else {
        invalid();
      }
    } else if (type == 44) {
      if (delay == null || offset + 9 > b.length || ++frames > 24) invalid();
      delay = null;
      final x = u16(offset),
          y = u16(offset + 2),
          fw = u16(offset + 4),
          fh = u16(offset + 6),
          packed = b[offset + 8];
      if (fw < 1 || fh < 1 || x + fw > w || y + fh > h) invalid();
      offset += 9;
      if ((packed & 128) != 0) offset += 3 * (1 << ((packed & 7) + 1));
      if (offset >= b.length || b[offset] < 2 || b[offset] > 8) invalid();
      offset++;
      if (blocks() == 0) invalid();
    } else {
      invalid();
    }
  }
  invalid();
}
