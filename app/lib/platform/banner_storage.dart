import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart' as hash;
import '../core/file_attachment.dart';
import '../core/identity.dart';
import '../core/remote_banner.dart';
import 'online_directory.dart';

class _BannerDigest implements Sink<hash.Digest> {
  hash.Digest? value;
  @override
  void add(hash.Digest data) {
    value = data;
  }

  @override
  void close() {}
}

/// Streams from the selected file directly to encrypted backend chunks. Neither
/// upload nor viewing creates a second original or a ciphertext file on disk.
class BannerStorage {
  final OnlineDirectory directory;
  BannerStorage(this.directory);
  Future<RemoteBanner> upload(File source, String name, String mime) async {
    final size = await source.length();
    if (size < 1 || size > RemoteBanner.maxBytes) {
      throw const FormatException('Choose a banner up to 20 MiB.');
    }
    final digest = await hash.sha256.bind(source.openRead()).first;
    final file = FileAttachment(
      id: randomId(),
      name: name,
      bytes: size,
      sha256: digest.toString(),
      key: base64Encode(randomBytes(32)),
      nonce: base64Encode(randomBytes(8)),
    );
    final banner = RemoteBanner.fromJson(
      RemoteBanner(directory.identity.id, mime, file).toJson(),
    );
    final opened = await directory.call('banner-open', {
      'id': file.id,
      'bytes': size,
    });
    if (opened['next'] != 0 || opened['complete'] != false) {
      throw const FormatException('Invalid banner upload response');
    }
    final sourceDigest = _BannerDigest(), input = await source.open();
    final checksum = hash.sha256.startChunkedConversion(sourceDigest);
    try {
      for (var index = 0; index < file.chunks; index++) {
        final plain = await input.read(file.chunkLength(index));
        checksum.add(plain);
        final bytes = await file.encrypt(index, plain);
        final result = await directory.call('banner-put', {
          'id': file.id,
          'index': index,
          'data': base64Encode(bytes),
        });
        if (result['next'] != index + 1) {
          throw const FormatException('Banner upload was not acknowledged');
        }
        await Future<void>.delayed(Duration.zero);
      }
      checksum.close();
      if (await input.length() != size ||
          sourceDigest.value.toString() != file.sha256) {
        throw StateError('The selected banner changed. Select it again.');
      }
      if ((await directory.call('banner-commit', {'id': file.id}))['ok'] !=
          true) {
        throw StateError('Banner was not saved by the server');
      }
      return banner;
    } finally {
      await input.close();
    }
  }

  Future<void> activate(RemoteBanner banner) async {
    if (banner.owner != directory.identity.id) {
      throw StateError('Banner owner mismatch');
    }
    if ((await directory.call('banner-activate', {
          'id': banner.file.id,
        }))['ok'] !=
        true) {
      throw StateError('Banner was not activated');
    }
  }

  Future<Uint8List> load(RemoteBanner banner, {bool Function()? active}) async {
    RemoteBanner.fromJson(banner.toJson());
    final file = banner.file;
    final head = await directory.call('banner-get', {
      'owner': banner.owner,
      'id': file.id,
    });
    if (head['id'] != file.id ||
        head['bytes'] != file.bytes ||
        head['chunks'] != file.chunks) {
      throw const FormatException('Banner changed');
    }
    final output = BytesBuilder(copy: false);
    for (var index = 0; index < file.chunks; index++) {
      if (active?.call() == false) {
        throw StateError('Banner viewing cancelled');
      }
      final part = await directory.call('banner-get', {
        'owner': banner.owner,
        'id': file.id,
        'index': index,
      });
      if (part['index'] != index ||
          part['data'] is! String ||
          part['data'].length > 87412) {
        throw const FormatException('Invalid banner download');
      }
      output.add(await file.decrypt(index, base64Decode(part['data'])));
      await Future<void>.delayed(Duration.zero);
    }
    final bytes = output.takeBytes();
    if (bytes.length != file.bytes ||
        hash.sha256.convert(bytes).toString() != file.sha256) {
      throw const FormatException('Banner integrity verification failed');
    }
    return bytes;
  }
}
