import 'dart:convert';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import '../core/expression_store.dart';
import '../core/expressions.dart';
import '../core/identity.dart';
import '../core/server_expression.dart';

typedef ServerExpressionRequest =
    Future<Map<String, dynamic>> Function(String op, Map<String, dynamic> data);

class ServerExpressionPage {
  final int revision, used, budget;
  final bool canUpload, canManage, canSave;
  final Map<String, dynamic> policy;
  final List<ServerExpression> assets;
  ServerExpressionPage(Map<String, dynamic> value, this.assets)
    : revision = value['revision'],
      used = value['used'],
      budget = value['budget'],
      canUpload = value['canUpload'],
      canManage = value['canManage'],
      canSave = value['canSave'],
      policy = Map<String, dynamic>.from(value['policy']);
}

class ServerExpressions {
  final ServerExpressionRequest request;
  ServerExpressions(this.request);
  Future<ServerExpressionPage> list({bool Function()? cancelled}) async {
    String? after;
    Map<String, dynamic>? first;
    final rows = <ServerExpression>[];
    for (;;) {
      _check(cancelled);
      final result = await request('expression-list', {'after': ?after});
      if (result['revision'] is! int ||
          result['used'] is! int ||
          result['budget'] is! int ||
          result['used'] < 0 ||
          result['budget'] < 1 ||
          result['canUpload'] is! bool ||
          result['canManage'] is! bool ||
          result['canSave'] is! bool ||
          result['policy'] is! Map ||
          result['assets'] is! List ||
          result['assets'].length > 32 ||
          result['more'] is! bool) {
        throw const FormatException('Invalid server expression library');
      }
      first ??= result;
      if (first['revision'] != result['revision']) {
        throw StateError(
          'Library changed; refresh to see the latest expressions.',
        );
      }
      for (final raw in result['assets']) {
        final item = ServerExpression.fromJson(raw);
        if (after != null && item.id.compareTo(after) <= 0) {
          throw const FormatException('Invalid expression page');
        }
        after = item.id;
        rows.add(item);
      }
      if (utf8.encode(jsonEncode(rows.map((e) => e.data).toList())).length >
          2 * 1024 * 1024) {
        throw const FormatException('Expression metadata budget exceeded');
      }
      if (!result['more']) break;
      if (result['assets'].isEmpty) {
        throw const FormatException('Invalid expression cursor');
      }
    }
    _check(cancelled);
    return ServerExpressionPage(first, rows);
  }

  void _check(bool Function()? cancelled) {
    if (cancelled?.call() == true) {
      throw StateError('Expression operation cancelled');
    }
  }

  Future<Uint8List?> thumbnail(String id) async {
    final data = (await request('expression-thumbnail', {
      'asset': id,
    }))['thumbnail'];
    if (data == null) return null;
    if (data is! Map ||
        data['data'] is! String ||
        data['data'].length > 87400) {
      throw const FormatException('Invalid expression preview');
    }
    final bytes = base64Decode(data['data']);
    if (bytes.length < 33 ||
        bytes.length > 65536 ||
        sha256.convert(bytes).toString() != data['sha256'] ||
        !const ListEquality().equal(bytes.sublist(0, 8), [
          137,
          80,
          78,
          71,
          13,
          10,
          26,
          10,
        ]) ||
        ByteData.sublistView(bytes).getUint32(16) < 1 ||
        ByteData.sublistView(bytes).getUint32(16) > 96 ||
        ByteData.sublistView(bytes).getUint32(20) < 1 ||
        ByteData.sublistView(bytes).getUint32(20) > 96) {
      throw const FormatException('Invalid expression preview');
    }
    return bytes;
  }

  Future<Uint8List> download(
    ServerExpression item, {
    required bool save,
    bool Function()? cancelled,
    void Function(double)? progress,
  }) async {
    final builder = BytesBuilder(copy: false),
        chunks = (item.bytes + 32767) ~/ 32768;
    for (var i = 0; i < chunks; i++) {
      _check(cancelled);
      final result = await request('expression-get', {
        'asset': item.id,
        'index': i,
        'purpose': save ? 'save' : 'use',
      });
      final current = ServerExpression.fromJson(result['asset']);
      if (current.id != item.id ||
          current.sha256 != item.sha256 ||
          current.bytes != item.bytes ||
          result['index'] != i ||
          result['data'] is! String ||
          result['data'].length > 43692) {
        throw const FormatException(
          'Expression changed; refresh before downloading',
        );
      }
      final bytes = base64Decode(result['data']);
      if (bytes.length != (i == chunks - 1 ? item.bytes - i * 32768 : 32768)) {
        throw const FormatException('Invalid expression chunk');
      }
      builder.add(bytes);
      progress?.call((i + 1) / chunks);
    }
    _check(cancelled);
    final bytes = builder.takeBytes();
    if (bytes.length != item.bytes ||
        sha256.convert(bytes).toString() != item.sha256) {
      throw const FormatException('Expression checksum mismatch');
    }
    return bytes;
  }

  Future<void> upload(
    ExpressionStore library,
    SavedExpression item, {
    bool exportable = true,
    bool Function()? cancelled,
    void Function(double)? progress,
  }) async {
    final bytes = await library.cache.bytes(item.file), id = randomId();
    final thumb = item.thumbnail == null
        ? null
        : await library.preview(item.id);
    var complete = false, begun = false;
    try {
      _check(cancelled);
      final result = await request('expression-begin', {
        'asset': id,
        'name': item.name,
        'kind': item.kind.name,
        'mime': item.mime,
        'bytes': bytes.length,
        'sha256': item.file.sha256,
        'keywords': item.keywords,
        'exportable': exportable,
        'thumbnail': thumb == null
            ? null
            : {
                'data': base64Encode(thumb),
                'sha256': sha256.convert(thumb).toString(),
              },
      });
      begun = true;
      final chunks = (bytes.length + 32767) ~/ 32768;
      if (result['next'] is! int ||
          result['next'] < 0 ||
          result['next'] > chunks) {
        throw const FormatException('Invalid upload cursor');
      }
      for (var i = result['next'] as int; i < chunks; i++) {
        _check(cancelled);
        final stop = (i + 1) * 32768 > bytes.length
            ? bytes.length
            : (i + 1) * 32768;
        final response = await request('expression-put', {
          'asset': id,
          'index': i,
          'data': base64Encode(Uint8List.sublistView(bytes, i * 32768, stop)),
        });
        if (response['next'] != i + 1) {
          throw const FormatException('Invalid upload acknowledgement');
        }
        progress?.call((i + 1) / chunks);
      }
      _check(cancelled);
      await request('expression-commit', {'asset': id});
      complete = true;
    } finally {
      if (begun && !complete) {
        try {
          await request('expression-delete', {'asset': id});
        } catch (_) {
          /* Pending reservations expire on the backend. */
        }
      }
    }
  }
}

// A tiny fixed-size comparison avoids adding another dependency for PNG magic.
class ListEquality {
  const ListEquality();
  bool equal(List<int> a, List<int> b) =>
      a.length == b.length &&
      Iterable<int>.generate(a.length).every((i) => a[i] == b[i]);
}
