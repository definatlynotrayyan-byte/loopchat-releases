import 'dart:convert';
import 'dart:io';
import '../core/message_links.dart';

bool publicPreviewAddress(InternetAddress address) {
  final bytes = address.rawAddress;
  if (bytes.length == 4) {
    return !(bytes[0] == 0 ||
        bytes[0] == 10 ||
        bytes[0] == 127 ||
        bytes[0] >= 224 ||
        bytes[0] == 169 && bytes[1] == 254 ||
        bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31 ||
        bytes[0] == 192 && bytes[1] == 168 ||
        bytes[0] == 100 && bytes[1] >= 64 && bytes[1] <= 127 ||
        bytes[0] == 198 &&
            (bytes[1] == 18 ||
                bytes[1] == 19 ||
                bytes[1] == 51 && bytes[2] == 100) ||
        bytes[0] == 192 && bytes[1] == 0 && (bytes[2] == 0 || bytes[2] == 2) ||
        bytes[0] == 203 && bytes[1] == 0 && bytes[2] == 113);
  }
  // Accept global-unicast IPv6 only. Reject loopback, ULA, link-local,
  // multicast and mapped IPv4; avoids rebinding through IPv6 aliases.
  return bytes.length == 16 &&
      bytes[0] & 0xe0 == 0x20 &&
      !(bytes[0] == 0x20 && bytes[1] == 0x02) &&
      !(bytes[1] == 1 &&
          (bytes[2] == 0x0d && bytes[3] == 0xb8 ||
              bytes[2] == 0 && bytes[3] == 0));
}

class LinkPreview {
  final Uri url;
  final String title, description;
  final Uri? image;
  LinkPreview(this.url, this.title, this.description, this.image);
}

/// No proxy/provider receives a private chat URL. Only explicit preview actions
/// invoke this client. Each redirect uses fresh validated DNS pinned to the
/// connection, with normal TLS host/certificate verification still enabled.
class LinkPreviews {
  final Future<List<InternetAddress>> Function(String) lookup;
  LinkPreviews({Future<List<InternetAddress>> Function(String)? lookup})
    : lookup = lookup ?? InternetAddress.lookup;
  Future<LinkPreview> load(String address) async {
    var url = safeWebUri(address);
    if (url == null || url.scheme != 'https') {
      throw const FormatException('Previews require a secure HTTPS link.');
    }
    for (var redirects = 0; redirects < 4; redirects++) {
      final addresses = await lookup(
        url!.host,
      ).timeout(const Duration(seconds: 6));
      if (addresses.isEmpty || addresses.any((a) => !publicPreviewAddress(a))) {
        throw const FormatException(
          'Private-network links cannot be previewed.',
        );
      }
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 6)
        ..findProxy = (_) => 'DIRECT';
      client.connectionFactory = (uri, proxyHost, proxyPort) async {
        if (uri.host != url!.host || proxyHost != null) {
          throw const FormatException('Unexpected preview destination');
        }
        return Socket.startConnect(addresses.first, uri.port);
      };
      try {
        final request = await client
            .getUrl(url)
            .timeout(const Duration(seconds: 6));
        request.followRedirects = false;
        request.headers.set(
          HttpHeaders.userAgentHeader,
          'LoopChat-LinkPreview/0.25',
        );
        request.headers.set(HttpHeaders.acceptHeader, 'text/html');
        final response = await request.close().timeout(
          const Duration(seconds: 6),
        );
        if (response.isRedirect) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          if (location == null) {
            throw const FormatException('Invalid preview redirect');
          }
          url = safeWebUri(url.resolve(location).toString());
          if (url == null || url.scheme != 'https') {
            throw const FormatException('Unsafe preview redirect');
          }
          continue;
        }
        if (response.statusCode != 200 ||
            response.headers.contentType?.mimeType != 'text/html') {
          throw const FormatException(
            'This site does not provide a public preview.',
          );
        }
        return await readPreviewHead(url, response);
      } finally {
        client.close(force: true);
      }
    }
    throw const FormatException('Too many preview redirects.');
  }
}

/// Metadata lives near the start of HTML. A large page body must not make a
/// valid title/description fail, or force downloading the whole page. Breaking
/// the subscription cancels the remaining response; encoded memory stays bounded.
Future<LinkPreview> readPreviewHead(Uri url, Stream<List<int>> response) async {
  const limit = 256 * 1024;
  final data = <int>[];
  await for (final part in response.timeout(const Duration(seconds: 6))) {
    data.addAll(part.take(limit - data.length));
    if (data.length == limit) break;
  }
  return parsePreview(url, utf8.decode(data, allowMalformed: true));
}

LinkPreview parsePreview(Uri url, String html) {
  final metadata = <String, String>{};
  for (final tag in RegExp(
    r'''<meta\b(?:[^>"']|"[^"]*"|'[^']*'){0,4096}>''',
    caseSensitive: false,
  ).allMatches(html)) {
    final attributes = <String, String>{};
    for (final attribute in RegExp(
      r'''([a-z-]+)\s*=\s*(["'])(.*?)\2''',
      caseSensitive: false,
      dotAll: true,
    ).allMatches(tag.group(0)!)) {
      attributes[attribute.group(1)!.toLowerCase()] = attribute.group(3)!;
    }
    final key = attributes['property'] ?? attributes['name'];
    if (key != null && attributes['content'] != null) {
      metadata[key.toLowerCase()] = attributes['content']!;
    }
  }
  String clean(String value, int limit) {
    value = value
        .replaceAll(RegExp(r'<[^>]*>'), '')
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return value.length > limit ? '${value.substring(0, limit)}…' : value;
  }

  final title =
      metadata['og:title'] ??
      RegExp(
        r'<title[^>]*>([\s\S]*?)</title>',
        caseSensitive: false,
      ).firstMatch(html)?.group(1) ??
      url.host;
  final image = metadata['og:image'];
  return LinkPreview(
    url,
    clean(title, 180),
    clean(metadata['og:description'] ?? metadata['description'] ?? '', 350),
    image == null ? null : safeWebUri(url.resolve(image).toString()),
  );
}
