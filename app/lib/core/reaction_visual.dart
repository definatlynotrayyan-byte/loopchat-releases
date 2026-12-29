import 'dart:convert';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';

/// A compact derivative travels inside the encrypted control. No public URLs,
/// remote file leases, or access to the sender's original library are required.
class ReactionVisual {
  final String name, mime;
  final Uint8List bytes;
  String get key =>
      'asset:${base64Url.encode(sha256.convert(bytes).bytes.take(18).toList()).replaceAll('=', '')}';
  ReactionVisual({
    required this.name,
    required this.mime,
    required Uint8List bytes,
  }) : bytes = Uint8List.fromList(bytes).asUnmodifiableView() {
    if (name.trim().isEmpty ||
        name.length > 48 ||
        RegExp(r'[\x00-\x1f]').hasMatch(name) ||
        bytes.length < 24 ||
        bytes.length > 16384) {
      throw const FormatException('Invalid custom reaction');
    }
    _checkImage(this.bytes, mime);
  }
  Map<String, dynamic> toJson() => {
    'name': name,
    'mime': mime,
    'bytes': base64.encode(bytes),
  };
  factory ReactionVisual.fromJson(dynamic data) {
    if (data is! Map ||
        data.length != 3 ||
        data['name'] is! String ||
        data['mime'] is! String ||
        data['bytes'] is! String ||
        data['bytes'].length > 21848) {
      throw const FormatException('Invalid custom reaction');
    }
    return ReactionVisual(
      name: data['name'],
      mime: data['mime'],
      bytes: base64.decode(data['bytes']),
    );
  }
  static bool customKey(String value) =>
      RegExp(r'^asset:[A-Za-z0-9_-]{24}$').hasMatch(value);
  static void _checkImage(Uint8List b, String mime) {
    int u16(int n) => b[n] | b[n + 1] << 8;
    int u32(int n) => ByteData.sublistView(b).getUint32(n);
    bool dimensions(int w, int h) => w > 0 && h > 0 && w <= 64 && h <= 64;
    if (mime == 'image/png' &&
        base64.encode(b.sublist(0, 8)) == 'iVBORw0KGgo=') {
      if (!dimensions(u32(16), u32(20))) {
        throw const FormatException('Reaction dimensions exceed budget');
      }
      var offset = 8;
      while (offset + 12 <= b.length) {
        final length = u32(offset),
            type = ascii.decode(
              b.sublist(offset + 4, offset + 8),
              allowInvalid: true,
            );
        if (length > b.length - offset - 12 || type == 'acTL') {
          throw const FormatException('Invalid reaction PNG');
        }
        offset += length + 12;
        if (type == 'IEND' && offset == b.length) return;
      }
    } else if (mime == 'image/gif' &&
        [
          'GIF87a',
          'GIF89a',
        ].contains(ascii.decode(b.sublist(0, 6), allowInvalid: true))) {
      if (!dimensions(u16(6), u16(8))) {
        throw const FormatException('Reaction dimensions exceed budget');
      }
      var offset = 13 + ((b[10] & 128) != 0 ? 3 * (1 << ((b[10] & 7) + 1)) : 0),
          frames = 0;
      void blocks() {
        while (offset < b.length) {
          final n = b[offset++];
          if (n == 0) return;
          offset += n;
        }
        throw const FormatException('Invalid reaction GIF');
      }

      while (offset < b.length) {
        final type = b[offset++];
        if (type == 59 && frames > 0 && offset == b.length) return;
        if (type == 33 && offset < b.length) {
          offset++;
          blocks();
        } else if (type == 44 && offset + 9 <= b.length) {
          if (++frames > 24 ||
              !dimensions(u16(offset + 4), u16(offset + 6)) ||
              u16(offset) + u16(offset + 4) > u16(6) ||
              u16(offset + 2) + u16(offset + 6) > u16(8)) {
            throw const FormatException('Reaction animation exceeds budget');
          }
          final packed = b[offset + 8];
          offset += 9;
          if ((packed & 128) != 0) offset += 3 * (1 << ((packed & 7) + 1));
          offset++;
          blocks();
        } else {
          throw const FormatException('Invalid reaction GIF');
        }
      }
    }
    throw const FormatException('Use a compact PNG or GIF reaction');
  }
}
