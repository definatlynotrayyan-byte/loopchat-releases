import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart' as hash;
import 'package:path_provider/path_provider.dart';
import '../core/file_attachment.dart';
import '../core/identity.dart';
import 'online_directory.dart';
import 'storage_capacity.dart';

class TransferPaused implements Exception {}

class FileTransferProgress {
  final int confirmedBytes, total;
  final String state;
  final String? error;
  FileTransferProgress(
    this.confirmedBytes,
    this.total,
    this.state, {
    this.error,
  });
  double get fraction => confirmedBytes / total;
}

/// At most four chunks per authenticated round trip. Temporary persistence
/// contains ciphertext only; the manifest/key remains in the existing vault.
class FileTransfers {
  final OnlineDirectory directory;
  final Future<Directory> Function() root;
  final void Function(String, FileTransferProgress)? changed;
  final Set<String> _paused = {};
  final Map<String, Future<void>> _downloads = {};
  bool _closed = false;
  FileTransfers(
    this.directory, {
    Future<Directory> Function()? root,
    this.changed,
  }) : root = root ?? defaultRoot;
  static Future<Directory> defaultRoot() async => Directory(
    '${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}encrypted-files',
  );
  Future<Directory> folder(FileAttachment file) async {
    FileAttachment.fromJson(file.toJson());
    return Directory(
      '${(await root()).path}${Platform.pathSeparator}${file.id}',
    ).create(recursive: true);
  }

  static Future<FileAttachment> stage(
    File source, {
    Future<Directory> Function()? root,
    String? name,
    void Function(int, int)? progress,
  }) async {
    final bytes = await source.length(),
        fileName = name ?? source.uri.pathSegments.last;
    if (bytes < 1 ||
        bytes > FileAttachment.chunkSize * 0xffffffff ||
        !safeAttachmentName(fileName)) {
      throw const FormatException('Invalid file name or size');
    }
    if (root == null) await StorageCapacity.require(bytes);
    final fingerprint = await hash.sha256.bind(source.openRead()).first;
    final file = FileAttachment(
      id: randomId(),
      name: fileName,
      bytes: bytes,
      sha256: fingerprint.toString(),
      key: base64Encode(randomBytes(32)),
      nonce: base64Encode(randomBytes(8)),
    );
    final directory = await (root ?? defaultRoot)();
    final folder = await Directory(
      '${directory.path}${Platform.pathSeparator}${file.id}',
    ).create(recursive: true);
    final input = await source.open();
    final staged = File('${folder.path}${Platform.pathSeparator}sealed.chunks');
    late RandomAccessFile output;
    try {
      output = await staged.open(mode: FileMode.write);
    } catch (_) {
      await input.close();
      rethrow;
    }
    bool outputClosed = false, complete = false;
    String? preparedDigest;
    var hashingClosed = false;
    final hashing = hash.sha256.startChunkedConversion(
      ChunkedConversionSink<hash.Digest>.withCallback((values) {
        preparedDigest = values.single.toString();
      }),
    );
    try {
      for (var index = 0; index < file.chunks; index++) {
        final plain = await input.read(file.chunkLength(index));
        hashing.add(plain);
        final encrypted = await file.encrypt(index, plain);
        await output.writeFrom(encrypted);
        progress?.call(
          (index * FileAttachment.chunkSize + plain.length),
          bytes,
        );
      }
      hashing.close();
      hashingClosed = true;
      if (await input.length() != bytes || preparedDigest != file.sha256) {
        throw StateError('The selected file changed during preparation.');
      }
      // One durable flush before publishing the manifest, rather than a disk
      // synchronization and file creation for every 64 KiB encrypted chunk.
      await output.flush();
      await output.close();
      outputClosed = true;
      // The second source digest rejects changes during preparation. Upload
      // authenticates each staged chunk again before any network transmission.
      complete = true;
      return file;
    } finally {
      if (!hashingClosed) hashing.close();
      await input.close();
      if (!outputClosed) await output.close();
      if (!complete) {
        if (await staged.exists()) await staged.delete();
        if (await folder.list(followLinks: false).isEmpty) {
          await folder.delete();
        }
      }
    }
  }

  static Stream<List<int>> _plaintextChunks(
    FileAttachment file,
    Directory folder,
  ) async* {
    final staged = File('${folder.path}${Platform.pathSeparator}sealed.chunks');
    if (await staged.exists()) {
      final input = await staged.open();
      try {
        if (await input.length() != file.bytes + file.chunks * 16) {
          throw const FormatException('Local encrypted file is incomplete');
        }
        for (var index = 0; index < file.chunks; index++) {
          yield await file.decrypt(
            index,
            await input.read(file.chunkLength(index) + 16),
          );
        }
      } finally {
        await input.close();
      }
      return;
    }
    for (var index = 0; index < file.chunks; index++) {
      yield await file.decrypt(
        index,
        await File(
          '${folder.path}${Platform.pathSeparator}$index.chunk',
        ).readAsBytes(),
      );
    }
  }

  static Future<List<int>> _localChunk(
    FileAttachment file,
    Directory folder,
    int index,
  ) async {
    final staged = File('${folder.path}${Platform.pathSeparator}sealed.chunks');
    if (!await staged.exists()) {
      return File(
        '${folder.path}${Platform.pathSeparator}$index.chunk',
      ).readAsBytes();
    }
    final input = await staged.open();
    try {
      if (await input.length() != file.bytes + file.chunks * 16) {
        throw const FormatException('Local encrypted file is incomplete');
      }
      await input.setPosition(index * (FileAttachment.chunkSize + 16));
      return await input.read(file.chunkLength(index) + 16);
    } finally {
      await input.close();
    }
  }

  void pause(String id) => _paused.add(id);
  void resume(String id) => _paused.remove(id);
  void close() {
    _closed = true;
  }

  void _check(String id) {
    if (_closed || _paused.contains(id)) throw TransferPaused();
  }

  void _progress(
    FileAttachment file,
    int bytes,
    String state, {
    String? error,
  }) => changed?.call(
    file.id,
    FileTransferProgress(bytes, file.bytes, state, error: error),
  );
  Future<void> upload(
    FileAttachment file,
    List<String> recipients, {
    String? group,
    int? groupRevision,
    Map<String, Object>? community,
  }) async {
    final local = await folder(file);
    _check(file.id);
    final status = await directory.call('file-open', {
      'id': file.id,
      'bytes': file.bytes,
      'recipients': recipients,
      'group': ?group,
      if (group != null) 'groupRevision': groupRevision,
      'community': ?community,
    });
    final start = status['next'];
    if (start is! int ||
        start < 0 ||
        start > file.chunks ||
        status['complete'] is! bool) {
      throw const FormatException('Invalid upload resume state');
    }
    final batchSize = const {2, 3, 4}.contains(status['batchSize'])
        ? status['batchSize'] as int
        : 1;
    for (var index = start; index < file.chunks;) {
      _check(file.id);
      final chunks = <Map<String, Object>>[];
      for (
        var offset = 0;
        offset < batchSize && index + offset < file.chunks;
        offset++
      ) {
        _check(file.id);
        final next = index + offset;
        final encrypted = await _localChunk(file, local, next);
        if (encrypted.length != file.chunkLength(next) + 16) {
          throw const FormatException('Local encrypted chunk is damaged');
        }
        // Authenticate every staged chunk; never weaken E2EE for throughput.
        await file.decrypt(next, encrypted);
        chunks.add({'index': next, 'data': base64Encode(encrypted)});
      }
      _check(file.id);
      final accepted = await directory.call('file-put', {
        'id': file.id,
        if (batchSize == 1) ...chunks.single else 'chunks': chunks,
      });
      index += chunks.length;
      if (accepted['next'] != index) {
        throw const FormatException('Invalid chunk acknowledgement');
      }
      _progress(
        file,
        index == file.chunks ? file.bytes : index * FileAttachment.chunkSize,
        'Uploading',
      );
      await Future<void>.delayed(Duration.zero); // Yield to text/receipt work.
    }
    _check(file.id);
    final committed = await directory.call('file-commit', {'id': file.id});
    if (committed['ok'] != true) {
      throw StateError('Attachment was not durably accepted.');
    }
    _progress(file, file.bytes, 'Uploaded');
  }

  Future<Map<int, List<int>>> _remoteChunks(
    FileAttachment file,
    int start,
  ) async {
    final received = await directory.call('file-get', {
      'id': file.id,
      'index': start,
      'count': 4,
    });
    final batch = received['chunks'];
    // Older backends ignore count and return a single legacy chunk.
    final List<dynamic> rows;
    if (batch == null) {
      rows = [received];
    } else if (batch is List &&
        batch.isNotEmpty &&
        batch.length <= 4 &&
        start + batch.length <= file.chunks &&
        received['next'] == start + batch.length) {
      rows = batch;
    } else {
      throw const FormatException('Invalid file download batch');
    }
    final output = <int, List<int>>{};
    for (var offset = 0; offset < rows.length; offset++) {
      final row = rows[offset], index = start + offset;
      if (row is! Map ||
          row['index'] != index ||
          row['data'] is! String ||
          (row['data'] as String).length > 87412) {
        throw const FormatException('Invalid file download');
      }
      final encrypted = base64Decode(row['data']);
      if (encrypted.length != file.chunkLength(index) + 16) {
        throw const FormatException('Invalid encrypted chunk length');
      }
      output[index] = encrypted;
    }
    return output;
  }

  Future<void> download(FileAttachment file) => _downloads.putIfAbsent(
    file.fingerprint,
    () => _download(file).whenComplete(() {
      _downloads.remove(file.fingerprint);
    }),
  );

  Future<void> _download(FileAttachment file) async {
    final local = await folder(file);
    _check(file.id);
    final sealed = File('${local.path}${Platform.pathSeparator}sealed.chunks');
    if (await sealed.exists()) {
      try {
        await verify(file);
        _progress(file, file.bytes, 'Downloaded');
        return;
      } on TransferPaused {
        rethrow;
      } on Exception {
        // Keep the old ciphertext until a complete authenticated replacement
        // is ready. Valid local chunks remain useful even if one is damaged.
        await _repairSealed(file, local, sealed);
        _progress(file, file.bytes, 'Downloaded');
        return;
      }
    }
    var pending = <int, List<int>>{};
    for (var index = 0; index < file.chunks; index++) {
      _check(file.id);
      final chunk = File('${local.path}${Platform.pathSeparator}$index.chunk');
      if (await chunk.exists()) {
        try {
          await file.decrypt(index, await chunk.readAsBytes());
          continue;
        } catch (_) {
          /* Re-fetch damaged local data. */
        }
      }
      if (!pending.containsKey(index)) {
        pending = await _remoteChunks(file, index);
      }
      _check(file.id);
      final encrypted = pending.remove(index)!;
      await file.decrypt(index, encrypted);
      await chunk.writeAsBytes(encrypted, flush: true);
      _progress(
        file,
        index * FileAttachment.chunkSize + file.chunkLength(index),
        'Downloading',
      );
    }
    final digest = await hash.sha256.bind(_plaintextChunks(file, local)).first;
    if (digest.toString() != file.sha256) {
      throw const FormatException('File integrity verification failed.');
    }
    _progress(file, file.bytes, 'Downloaded');
  }

  Future<void> _repairSealed(
    FileAttachment file,
    Directory local,
    File sealed,
  ) async {
    final repaired = File('${sealed.path}.${randomId()}.repair');
    final output = await repaired.open(mode: FileMode.write);
    var closed = false;
    try {
      Stream<List<int>> chunks() async* {
        var remote = <int, List<int>>{};
        for (var index = 0; index < file.chunks; index++) {
          _check(file.id);
          List<int>? encrypted, plain;
          try {
            encrypted = await _localChunk(file, local, index);
            plain = await file.decrypt(index, encrypted);
          } on Exception {
            encrypted = null;
          }
          if (plain == null) {
            if (!remote.containsKey(index)) {
              remote = await _remoteChunks(file, index);
            }
            encrypted = remote.remove(index)!;
            plain = await file.decrypt(index, encrypted);
          }
          _check(file.id);
          await output.writeFrom(encrypted!);
          _progress(
            file,
            index * FileAttachment.chunkSize + plain.length,
            'Downloading',
          );
          yield plain;
        }
      }

      final digest = await hash.sha256.bind(chunks()).first;
      if (digest.toString() != file.sha256) {
        throw const FormatException('File integrity verification failed.');
      }
      _check(file.id);
      await output.flush();
      await output.close();
      closed = true;
      await repaired.rename(sealed.path);
    } finally {
      if (!closed) await output.close();
      if (await repaired.exists()) await repaired.delete();
    }
  }

  /// Display-only path: authenticate cloud/local chunks into bounded memory.
  /// Receiving a preview never creates a directory or saves another file.
  Future<Uint8List> imagePreview(
    FileAttachment file, {
    bool Function()? active,
  }) async {
    FileAttachment.fromJson(file.toJson());
    if (!file.imageCandidate || file.bytes > 20 * 1024 * 1024) {
      throw StateError('This image is too large for an inline preview.');
    }
    final local = Directory(
      '${(await root()).path}${Platform.pathSeparator}${file.id}',
    );
    final output = BytesBuilder(copy: false);
    var pending = <int, List<int>>{};
    for (var index = 0; index < file.chunks; index++) {
      _check(file.id);
      if (active != null && !active()) throw TransferPaused();
      List<int>? plain;
      final chunk = File('${local.path}${Platform.pathSeparator}$index.chunk');
      if (await chunk.exists() ||
          await File(
            '${local.path}${Platform.pathSeparator}sealed.chunks',
          ).exists()) {
        try {
          plain = await file.decrypt(
            index,
            await _localChunk(file, local, index),
          );
        } catch (_) {
          // The authoritative encrypted copy can recover a damaged cache.
        }
      }
      if (plain == null) {
        if (!pending.containsKey(index)) {
          pending = await _remoteChunks(file, index);
        }
        _check(file.id);
        if (active != null && !active()) throw TransferPaused();
        plain = await file.decrypt(index, pending.remove(index)!);
      }
      if (active != null && !active()) throw TransferPaused();
      output.add(plain);
    }
    final bytes = output.takeBytes();
    if (bytes.length != file.bytes ||
        hash.sha256.convert(bytes).toString() != file.sha256) {
      throw const FormatException('Image integrity verification failed.');
    }
    return bytes;
  }

  /// Called only after the user selects a destination; never executes a file.
  Stream<List<int>> plaintext(FileAttachment file) async* {
    yield* _plaintextChunks(file, await folder(file));
  }

  Future<void> verify(FileAttachment file) async {
    final digest = await hash.sha256.bind(plaintext(file)).first;
    if (digest.toString() != file.sha256) {
      throw const FormatException('File integrity verification failed.');
    }
  }

  Future<void> save(FileAttachment file, File destination) async {
    final local = await folder(file);
    final verified = await hash.sha256
        .bind(_plaintextChunks(file, local))
        .first;
    if (verified.toString() != file.sha256) {
      throw const FormatException('File integrity verification failed.');
    }
    final output = destination.openWrite();
    try {
      await output.addStream(_plaintextChunks(file, local));
      await output.flush();
    } finally {
      await output.close();
    }
  }

  Future<void> cancelUpload(FileAttachment file) async {
    pause(file.id);
    final result = await directory.call('file-cancel', {'id': file.id});
    if (result['ok'] != true) {
      throw StateError('Upload cancellation was not confirmed.');
    }
    _progress(file, 0, 'Cancelled');
  }
}
