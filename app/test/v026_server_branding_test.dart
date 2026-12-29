import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/server_branding.dart';

void main() {
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
  );
  test('Compact server image remains intact across account serialization', () {
    final image = ServerBrandImage(png, 'icon');
    final restored = ServerBrandImage.fromJson(
      jsonDecode(jsonEncode(image.toJson())),
      'icon',
    );
    expect(restored.bytes, png);
    expect(() => restored.bytes[0] = 0, throwsUnsupportedError);
  });
  test(
    'Tampered images, inappropriate aspect ratios and oversized encodings fail',
    () {
      final value = ServerBrandImage(png, 'icon').toJson();
      expect(
        () => ServerBrandImage.fromJson({...value, 'sha256': '0' * 64}, 'icon'),
        throwsFormatException,
      );
      expect(
        () => ServerBrandImage.fromJson(value, 'banner'),
        throwsFormatException,
      );
      expect(
        () =>
            ServerBrandImage.fromJson({...value, 'data': 'a' * 50000}, 'icon'),
        throwsFormatException,
      );
      expect(
        () => ServerBrandImage.fromJson({
          ...value,
          'url': 'https://untrusted.example',
        }, 'icon'),
        throwsFormatException,
      );
    },
  );
}
