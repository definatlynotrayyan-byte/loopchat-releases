import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/file_attachment.dart';
import 'package:loopchat/core/connection_config.dart';
import 'package:loopchat/platform/gif_catalog.dart';

void main() {
  test('attachment names cannot reference devices or mask extensions', () {
    for (final name in [r'CONIN$.txt', 'com¹.pdf', 'lpt²', 'AUX .zip',
      'photo\u200f.exe', 'cover\u2028.txt', '../report', r'a\file']) {
      expect(safeAttachmentName(name), isFalse);
    }
    expect(safeAttachmentName('My photo 1.png'), isTrue);
  });
  test('call host is pinned and an empty pin disables calls', () {
    const origin = 'wss://call.example.org';
    expect(trustedCallOrigin(Uri.parse(origin), ''), isFalse);
    expect(trustedCallOrigin(Uri.parse('$origin/'), origin), isTrue);
    for (final suffix in ['.example.com', '?key', '#fragment', '/path', '@other.org']) {
      expect(trustedCallOrigin(Uri.parse('$origin$suffix'), origin), isFalse);
    }
  });
  test('GIF configuration accepts only a credential-free HTTPS origin', () {
    for (final origin in ['', 'http://example.org', 'https://user@example.org',
      'https://example.org/path', 'https://example.org?x=1']) {
      expect(GifCatalog(proxy: origin).configured, isFalse);
    }
  });
}
