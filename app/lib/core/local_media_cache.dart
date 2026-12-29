import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'file_attachment.dart';
import 'identity.dart';

class LocalMediaUnavailable implements Exception {
  const LocalMediaUnavailable();
  @override
  String toString() => 'Saved media needs to be downloaded again.';
}

/// Compatible with FileTransfers' sealed.chunks format. Reads/re-keying never
/// contact the network or place a plaintext original on disk.
class LocalMediaCache {
  final Future<Directory> Function() root;
  LocalMediaCache(this.root);
  Future<Directory> folder(FileAttachment file) async {
    FileAttachment.fromJson(file.toJson());
    return Directory(
      '${(await root()).path}${Platform.pathSeparator}${file.id}',
    );
  }

  Stream<List<int>> read(FileAttachment file) async* {
    final dir = await folder(file);
    final sealed = File('${dir.path}${Platform.pathSeparator}sealed.chunks');
    if (await sealed.exists()) {
      final input = await sealed.open();
      try {
        if (await input.length() != file.bytes + 16 * file.chunks) {
          throw const FormatException('Saved media is incomplete');
        }
        for (var i = 0; i < file.chunks; i++) {
          yield await file.decrypt(
            i,
            await input.read(file.chunkLength(i) + 16),
          );
        }
      } finally {
        await input.close();
      }
    } else {
      for (var i = 0; i < file.chunks; i++) {
        yield await file.decrypt(
          i,
          await File(
            '${dir.path}${Platform.pathSeparator}$i.chunk',
          ).readAsBytes(),
        );
      }
    }
  }

  Future<void> verify(FileAttachment file) async {
    var length = 0;
    final digest = await sha256
        .bind(
          read(file).map((part) {
            length += part.length;
            return part;
          }),
        )
        .first;
    if (length != file.bytes || digest.toString() != file.sha256) {
      throw const FormatException('Saved media failed integrity verification');
    }
  }

  Future<Uint8List> bytes(
    FileAttachment file, {
    int maxBytes = 8 * 1024 * 1024,
  }) async {
    if (file.bytes > maxBytes) {
      throw StateError('Media exceeds the preview budget');
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in read(file)) {
      builder.add(chunk);
    }
    final data = builder.takeBytes();
    if (data.length != file.bytes ||
        sha256.convert(data).toString() != file.sha256) {
      throw const FormatException('Saved media failed integrity verification');
    }
    return data;
  }

  Future<void> save(FileAttachment file, File destination) async {
    // Verify before opening a user's chosen destination for replacement.
    await verify(file);
    final output = destination.openWrite();
    try {
      await output.addStream(read(file));
      await output.flush();
    } finally {
      await output.close();
    }
  }

  /// An app-owned, uniquely named playback file can be populated in one pass.
  /// No player receives it until all AEAD chunks and the whole digest verify.
  /// User-selected export destinations keep the separate verify-first path.
  Future<void> materialize(FileAttachment file, File temporary) async {
    if (await temporary.exists()) {
      throw StateError('Playback file already exists');
    }
    final output = await temporary.open(mode: FileMode.write);
    var complete = false, hashingClosed = false, outputClosed = false;
    String? digest;
    final hashing = sha256.startChunkedConversion(
      ChunkedConversionSink<Digest>.withCallback(
        (values) => digest = values.single.toString(),
      ),
    );
    try {
      var length = 0;
      final input = read(file)
          .handleError((Object _, StackTrace _) {
            throw const LocalMediaUnavailable();
          })
          .map((part) {
            length += part.length;
            hashing.add(part);
            return part;
          });
      await for (final part in input) {
        await output.writeFrom(part);
      }
      hashing.close();
      hashingClosed = true;
      if (length != file.bytes || digest != file.sha256) {
        throw const LocalMediaUnavailable();
      }
      await output.flush();
      await output.close();
      outputClosed = true;
      complete = true;
    } finally {
      if (!hashingClosed) hashing.close();
      try {
        if (!outputClosed) await output.close();
      } finally {
        if (!complete && await temporary.exists()) await temporary.delete();
      }
    }
  }

  Future<FileAttachment> importFile(File source, {String? name}) async {
    final length = await source.length();
    if (length < 1 || length > 8 * 1024 * 1024) {
      throw const FormatException('Choose an expression up to 8 MB');
    }
    final digest = (await sha256.bind(source.openRead()).first).toString();
    final input = await source.open();
    try {
      return await _write(
        length,
        digest,
        name ?? source.uri.pathSegments.last,
        (size) => input.read(size),
      );
    } finally {
      await input.close();
    }
  }

  Future<FileAttachment> importBytes(Uint8List data, String name) async {
    if (data.isEmpty || data.length > 8 * 1024 * 1024) {
      throw const FormatException('Choose an expression up to 8 MB');
    }
    var offset = 0;
    return _write(data.length, sha256.convert(data).toString(), name, (
      size,
    ) async {
      final part = Uint8List.sublistView(data, offset, offset + size);
      offset += size;
      return part;
    });
  }

  Future<FileAttachment> rekey(
    FileAttachment file,
    LocalMediaCache destination, {
    int maxBytes = 8 * 1024 * 1024,
  }) async {
    final source = StreamIterator(read(file));
    try {
      return await destination._write(file.bytes, file.sha256, file.name, (
        size,
      ) async {
        if (!await source.moveNext() || source.current.length != size) {
          throw const FormatException('Saved media is incomplete');
        }
        return Uint8List.fromList(source.current);
      }, maxBytes: maxBytes);
    } finally {
      await source.cancel();
    }
  }

  Future<FileAttachment> _write(
    int length,
    String digest,
    String name,
    Future<Uint8List> Function(int) readChunk, {
    int maxBytes = 8 * 1024 * 1024,
  }) async {
    if (maxBytes < 1 ||
        maxBytes > FileAttachment.chunkSize * 0xffffffff ||
        length < 1 ||
        length > maxBytes ||
        !safeAttachmentName(name)) {
      throw const FormatException('Choose an expression up to 8 MB');
    }
    final file = FileAttachment(
      id: randomId(),
      name: name,
      bytes: length,
      sha256: digest,
      key: base64Encode(randomBytes(32)),
      nonce: base64Encode(randomBytes(8)),
    );
    final dir = await (await folder(file)).create(recursive: true);
    RandomAccessFile? output;
    var closed = false, success = false;
    try {
      output = await File(
        '${dir.path}${Platform.pathSeparator}sealed.chunks',
      ).open(mode: FileMode.write);
      for (var i = 0; i < file.chunks; i++) {
        final part = await readChunk(file.chunkLength(i));
        if (part.length != file.chunkLength(i)) {
          throw const FormatException('Media changed while importing');
        }
        await output.writeFrom(await file.encrypt(i, part));
      }
      await output.flush();
      await output.close();
      closed = true;
      await verify(file);
      success = true;
      return file;
    } finally {
      if (!closed) await output?.close();
      if (!success) await remove(file);
    }
  }

  Future<void> remove(FileAttachment file) async {
    final dir = await folder(file);
    if (await FileSystemEntity.type(dir.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      return;
    }
    // Delete only our named encrypted payloads. Never recursively traverse a
    // directory supplied by a manifest or follow a link into another folder.
    await for (final item in dir.list(followLinks: false)) {
      final name = item.uri.pathSegments.last;
      if (item is File &&
          (name == 'sealed.chunks' || RegExp(r'^\d+\.chunk$').hasMatch(name))) {
        await item.delete();
      }
    }
    if (await dir.list(followLinks: false).isEmpty) await dir.delete();
  }
}
