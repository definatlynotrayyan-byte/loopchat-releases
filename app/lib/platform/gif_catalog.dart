import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import '../core/gifs.dart';
import '../core/profile.dart';

class CatalogGif {
  final GifBookmark bookmark;
  final Uri preview;
  CatalogGif(this.bookmark, this.preview);
  factory CatalogGif.fromJson(dynamic j) {
    if (j is! Map || j['media_formats'] is! Map) {
      throw const FormatException('Invalid GIF result');
    }
    final formats = j['media_formats'] as Map;
    final format = formats['tinygif'] ?? formats['gif'];
    if (format is! Map ||
        format['url'] is! String ||
        format['dims'] is! List ||
        format['dims'].length != 2 ||
        format['dims'].any((v) => v is! int || v < 1 || v > 8192)) {
      throw const FormatException('Invalid GIF preview');
    }
    final bookmark = GifBookmark.fromJson({
      'id': j['id'],
      'title': j['title'],
      'page': j['itemurl'] ?? j['url'],
    });
    final uri = Uri.parse(format['url']);
    if (!GifCatalog.safeMedia(uri)) {
      throw const FormatException('Invalid GIF media address');
    }
    return CatalogGif(bookmark, uri);
  }
}

class GifPage {
  final List<CatalogGif> items;
  final String next;
  GifPage(this.items, this.next);
  factory GifPage.fromJson(dynamic j) {
    if (j is! Map ||
        j['results'] is! List ||
        j['results'].length > 50 ||
        (j['next'] != null &&
            (j['next'] is! String || j['next'].length > 1024))) {
      throw const FormatException('Invalid GIF catalog response');
    }
    return GifPage(
      List.unmodifiable(j['results'].map<CatalogGif>(CatalogGif.fromJson)),
      j['next'] ?? '',
    );
  }
}

typedef GifFetch = Future<Uint8List> Function(Uri uri, int limit);

class GifRateLimitException implements Exception {
  final Duration retryAfter;
  const GifRateLimitException([this.retryAfter = const Duration(minutes: 1)]);
  @override
  String toString() =>
      'GIF search limit reached. Try again later, or use Favorites.';
}

/// The publisher keeps the provider credential in a relay secret.
class GifCatalog {
  final String proxy;
  final GifFetch _fetch;
  final _previews = <String, MediaAsset>{};
  final _pending = <String, Future<MediaAsset>>{};
  final _waiting = <Completer<void>>[];
  int _active = 0, _cachedBytes = 0;
  DateTime? _retryAt;
  static const previewCacheBytes = 6 * 1024 * 1024;
  GifCatalog({this.proxy = const String.fromEnvironment('LOOPCHAT_GIF_PROXY_URL'), GifFetch? fetch})
      : _fetch = fetch ?? _direct;
  bool get configured {
    final uri = Uri.tryParse(proxy);
    return uri != null && uri.scheme == 'https' && uri.host.isNotEmpty && uri.port == 443 &&
      uri.userInfo.isEmpty && !uri.hasQuery && !uri.hasFragment && (uri.path.isEmpty || uri.path == '/');
  }
  static bool safeMedia(Uri uri) =>
      uri.scheme == 'https' &&
      uri.host == 'static.klipy.com' &&
      uri.port == 443 &&
      uri.userInfo.isEmpty &&
      !uri.hasFragment &&
      uri.toString().length <= 4096;

  Future<dynamic> _api(String endpoint, Map<String, String> parameters) async {
    if (!configured) {
      throw StateError('GIF search is not available in this version.');
    }
    if (_retryAt case final retry? when DateTime.now().isBefore(retry)) {
      throw GifRateLimitException(retry.difference(DateTime.now()));
    }
    final uri = Uri.parse(proxy).replace(path: '/gifs/v2/$endpoint', queryParameters: {
      'contentfilter': 'high',
      'media_filter': 'gif,tinygif',
      ...parameters,
    });
    try {
      final bytes = await _fetch(
        uri,
        512 * 1024,
      ).timeout(const Duration(seconds: 12));
      if (bytes.length > 512 * 1024) {
        throw const FormatException('Oversized response');
      }
      return jsonDecode(utf8.decode(bytes));
    } on GifRateLimitException catch (error) {
      _retryAt = DateTime.now().add(error.retryAfter);
      rethrow;
    } catch (_) {
      throw StateError('GIF service unavailable. Try again with internet.');
    }
  }

  Future<GifPage> search(String query, {String next = ''}) async {
    if (query.length > 120 || next.length > 1024) {
      throw const FormatException('Search is too long');
    }
    return GifPage.fromJson(
      await _api(query.trim().isEmpty ? 'featured' : 'search', {
        'limit': '12',
        if (query.trim().isNotEmpty) 'q': query,
        if (next.isNotEmpty) 'pos': next,
      }),
    );
  }

  Future<CatalogGif> resolve(GifBookmark bookmark) async {
    final page = GifPage.fromJson(await _api('posts', {'ids': bookmark.id}));
    final result = page.items
        .where((g) => g.bookmark.id == bookmark.id)
        .firstOrNull;
    if (result == null) throw StateError('This GIF is no longer available.');
    return result;
  }

  Future<void> registerShare(GifBookmark bookmark, String query) async {
    await _api('registershare', {
      'id': bookmark.id,
      if (query.isNotEmpty) 'q': query,
    });
  }

  Future<MediaAsset> preview(CatalogGif gif) async {
    if (!safeMedia(gif.preview)) {
      throw const FormatException('Invalid GIF preview');
    }
    final address = gif.preview.toString();
    final cached = _previews.remove(address);
    if (cached != null) {
      _previews[address] = cached;
      return cached;
    }
    final pending = _pending[address];
    if (pending != null) return pending;
    if (_pending.length >= 24) {
      throw StateError('Too many GIF previews. Try again.');
    }
    final loading = _preview(gif);
    _pending[address] = loading;
    try {
      final asset = await loading;
      while (_previews.isNotEmpty &&
          (_cachedBytes + asset.bytes.length > previewCacheBytes ||
              _previews.length >= 12)) {
        _cachedBytes -= _previews.remove(_previews.keys.first)!.bytes.length;
      }
      _previews[address] = asset;
      _cachedBytes += asset.bytes.length;
      return asset;
    } finally {
      _pending.remove(address);
    }
  }

  Future<MediaAsset> _preview(CatalogGif gif) async {
    // Bound parallel preview transfers on small tablets. Queue waiters inherit
    // a released slot; search requests remain independent and responsive.
    if (_active >= 3) {
      final turn = Completer<void>();
      _waiting.add(turn);
      await turn.future;
    } else {
      _active++;
    }
    try {
      // Transient display bytes only: never written into the vault or onto disk.
      final bytes = await _fetch(
        gif.preview,
        MediaAsset.maxBytes,
      ).timeout(const Duration(seconds: 12));
      final asset = MediaAsset('GIF.gif', bytes);
      if (asset.mime != 'image/gif') throw const FormatException('Invalid GIF');
      return asset;
    } catch (_) {
      throw StateError('GIF preview unavailable. Try again with internet.');
    } finally {
      if (_waiting.isNotEmpty) {
        _waiting.removeAt(0).complete();
      } else {
        _active--;
      }
    }
  }

  static Future<Uint8List> _direct(Uri uri, int limit) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    final deadline = Timer(
      const Duration(seconds: 12),
      () => client.close(force: true),
    );
    try {
      final request = await client.getUrl(uri);
      request.followRedirects = false;
      final response = await request.close();
      if (response.statusCode == 429) {
        final seconds =
            int.tryParse(response.headers.value('retry-after') ?? '') ?? 60;
        throw GifRateLimitException(Duration(seconds: seconds.clamp(1, 3600)));
      }
      if (response.statusCode != 200 || response.contentLength > limit) {
        throw const HttpException('GIF request failed');
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response) {
        if (bytes.length + chunk.length > limit) {
          throw const HttpException('GIF exceeds display limit');
        }
        bytes.add(chunk);
      }
      return bytes.takeBytes();
    } finally {
      deadline.cancel();
      client.close(force: true);
    }
  }
}
