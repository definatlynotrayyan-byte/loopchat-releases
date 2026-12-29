import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'expressions.dart';
import 'file_attachment.dart';
import 'local_media_cache.dart';
import 'store.dart';

class ExpressionStore {
  final ChatStore store;
  final LocalMediaCache cache;
  final void Function() changed;
  Future<void> _tail = Future.value();
  bool _closed = false;
  ExpressionStore(this.store, this.cache, {required this.changed});
  ExpressionCatalog get catalog => store.social.expressions;
  Future<T> _job<T>(Future<T> Function() operation) {
    if (_closed) {
      return Future.error(StateError('The expression library is closed'));
    }
    final task = _tail.then((_) {
      return operation();
    });
    _tail = task.then<void>((_) {}, onError: (Object e, StackTrace s) {});
    return task;
  }

  Future<void> _commit(ExpressionCatalog value) async {
    final before = catalog;
    store.social.expressions = value;
    try {
      await store.save();
    } catch (_) {
      store.social.expressions = before;
      rethrow;
    }
    changed();
  }

  Future<SavedExpression> import({
    File? source,
    Uint8List? bytes,
    required String name,
    required String mime,
    required ExpressionKind kind,
    Uint8List? thumbnail,
    List<String> keywords = const [],
    bool favorite = false,
    String? originServer,
    String? originName,
    String? originAsset,
  }) => _job(() async {
    if ((source == null) == (bytes == null)) {
      throw ArgumentError('Choose one media source');
    }
    final size = source != null ? await source.length() : bytes!.length;
    if (size < 1 ||
        size > 8 * 1024 * 1024 ||
        size + (thumbnail?.length ?? 0) + catalog.usedBytes > catalog.budget) {
      throw StateError(
        'Saved-media storage is full. Remove an item or raise the library budget.',
      );
    }
    final extension = const {
      'image/png': 'png',
      'image/jpeg': 'jpg',
      'image/webp': 'webp',
      'image/gif': 'gif',
      'video/mp4': 'mp4',
      'video/webm': 'webm',
      'audio/mpeg': 'mp3',
      'audio/mp4': 'm4a',
      'audio/ogg': 'ogg',
      'audio/wav': 'wav',
    }[mime];
    if (extension == null) {
      throw const FormatException('Unsupported expression format');
    }
    FileAttachment? file, thumb;
    var saved = false;
    try {
      file = source != null
          ? await cache.importFile(source, name: 'loop-${kind.name}.$extension')
          : await cache.importBytes(bytes!, 'loop-${kind.name}.$extension');
      if (thumbnail != null) {
        if (thumbnail.length > 64 * 1024) {
          throw const FormatException('Expression preview is too large');
        }
        thumb = await cache.importBytes(thumbnail, 'preview.png');
      }
      final expression = SavedExpression.fromJson(
        SavedExpression(
          name: name.trim(),
          mime: mime,
          kind: kind,
          file: file,
          thumbnail: thumb,
          keywords: keywords,
          favorite: favorite,
          createdAt: DateTime.now().millisecondsSinceEpoch,
          originServer: originServer,
          originName: originName,
          originAsset: originAsset,
        ).toJson(),
      );
      await _commit(catalog.put(expression));
      saved = true;
      return expression;
    } finally {
      if (!saved) {
        if (file != null) await cache.remove(file);
        if (thumb != null) await cache.remove(thumb);
      }
    }
  });
  Future<void> edit(
    String id, {
    String? name,
    List<String>? keywords,
    bool? favorite,
    String? pack,
  }) => _job(() async {
    final entry = catalog.entries[id];
    if (entry == null) throw StateError('Expression is no longer saved');
    await _commit(
      catalog.put(
        entry.edited(
          name: name,
          keywords: keywords,
          favorite: favorite,
          pack: pack,
        ),
      ),
    );
  });
  Future<void> used(String id) => _job(() async {
    final entry = catalog.entries[id];
    if (entry != null) {
      await _commit(
        catalog.put(
          entry.edited(lastUsed: DateTime.now().millisecondsSinceEpoch),
        ),
      );
    }
  });
  Future<void> setBudget(int bytes) =>
      _job(() => _commit(catalog.withBudget(bytes)));
  Future<void> remove(String id) => _job(() async {
    final entry = catalog.entries[id];
    if (entry == null) return;
    // Commit first. A failed account save must retain the original usable data.
    await _commit(catalog.remove(id));
    await cache.remove(entry.file);
    if (entry.thumbnail != null) await cache.remove(entry.thumbnail!);
  });
  Future<Uint8List> preview(String id) => _job(() async {
    final entry = catalog.entries[id];
    if (entry == null || entry.thumbnail == null) {
      throw StateError('No saved preview');
    }
    return cache.bytes(entry.thumbnail!, maxBytes: 64 * 1024);
  });

  Future<FileAttachment> prepare(String id, LocalMediaCache outgoing) => _job(
    () async {
      final entry = catalog.entries[id];
      if (entry == null) throw StateError('Expression is no longer saved');
      // Fresh ID/key/nonce for each send; a saved object can never accidentally
      // reuse another conversation's remote file lease or encrypted recipients.
      return cache.rekey(entry.file, outgoing);
    },
  );

  Future<void> close() async {
    _closed = true;
    await _tail;
  }
}
