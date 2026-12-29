import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/platform/link_previews.dart';

void main() {
  test(
    'Large public HTML keeps its metadata and cancels the body at 256 KiB',
    () async {
      var cancelled = false;
      final response = StreamController<List<int>>(
        onCancel: () => cancelled = true,
      );
      final head = readPreviewHead(
        Uri.parse('https://example.com/video'),
        response.stream,
      );
      response.add(
        utf8.encode(
          '<meta property="og:title" content="Video title"><meta name="description" content="Public description">',
        ),
      );
      response.add(List.filled(1024 * 1024, 65));
      final preview = await head;
      expect(preview.title, 'Video title');
      expect(preview.description, 'Public description');
      expect(cancelled, isTrue);
      await response.close();
    },
  );
  test(
    'Preview parser renders plain text, domain and metadata without executing HTML',
    () {
      final preview = parsePreview(
        Uri.parse('https://example.com/video'),
        '<meta content="Title &amp; details" property="og:title"><meta name="description" content="<script>nothing executes</script> hello"><meta property="og:image" content="javascript:alert(1)">',
      );
      expect(preview.title, 'Title & details');
      expect(preview.description, 'nothing executes hello');
      expect(preview.image, isNull);
    },
  );
  test(
    'Real address validation / simulated DNS: block private IPv4, mapped IPv6 and local redirects before a socket opens',
    () async {
      for (final ip in [
        '127.0.0.1',
        '10.0.0.1',
        '192.168.0.1',
        '169.254.169.254',
        '100.64.0.1',
        '::1',
        '::ffff:127.0.0.1',
        'fd00::1',
        'fe80::1',
        '2002:7f00:1::',
      ]) {
        expect(publicPreviewAddress(InternetAddress(ip)), false, reason: ip);
      }
      expect(publicPreviewAddress(InternetAddress('8.8.8.8')), true);
      expect(
        publicPreviewAddress(InternetAddress('2606:4700:4700::1111')),
        true,
      );
      final previews = LinkPreviews(
        lookup: (_) async => [InternetAddress('127.0.0.1')],
      );
      await expectLater(
        previews.load('https://example.com/'),
        throwsFormatException,
      );
    },
  );
}
