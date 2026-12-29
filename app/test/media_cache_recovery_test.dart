import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/file_attachment.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/local_media_cache.dart';
import 'package:loopchat/platform/file_transfers.dart';
import 'package:loopchat/platform/online_directory.dart';

// Real encrypted disk cache and AEAD; only the hosting service is simulated.
class _Chunks extends OnlineDirectory {
  final Map<int, String> chunks;
  final requested = <int>[];
  Completer<void>? gate, started;
  _Chunks(this.chunks) : super(DeviceIdentity('', ''), 'wss://files.example');
  @override
  Future<Map<String, dynamic>> call(
    String action,
    Map<String, dynamic> data,
  ) async {
    if (action != 'file-get') throw StateError('Unexpected operation');
    final index = data['index'] as int;
    requested.add(index);
    if (started != null && !started!.isCompleted) started!.complete();
    await gate?.future;
    return {'index': index, 'data': chunks[index]};
  }
}

class _CountingCache extends LocalMediaCache {
  int reads = 0;
  _CountingCache(super.root);
  @override
  Stream<List<int>> read(FileAttachment file) {
    reads++;
    return super.read(file);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late _CountingCache cache;
  late FileAttachment file;
  late File sealed;
  late Uint8List original;
  late List<int> ciphertext;
  late _Chunks remote;
  late FileTransfers transfer;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('loopchat-media-recovery-');
    cache = _CountingCache(() async => root);
    original = Uint8List.fromList(List.generate(150000, (i) => i % 251));
    file = await cache.importBytes(original, 'sample.MOV');
    cache.reads = 0;
    sealed = File('${(await cache.folder(file)).path}/sealed.chunks');
    ciphertext = await sealed.readAsBytes();
    final chunks = <int, String>{};
    var offset = 0;
    for (var i = 0; i < file.chunks; i++) {
      final end = offset + file.chunkLength(i) + 16;
      chunks[i] = base64Encode(ciphertext.sublist(offset, end));
      offset = end;
    }
    remote = _Chunks(chunks);
    transfer = FileTransfers(remote, root: () async => root);
  });
  tearDown(() async {
    transfer.close();
    remote.close();
    await root.delete(recursive: true);
  });
  Future<void> damage() async {
    final bad = List<int>.from(ciphertext);
    bad[FileAttachment.chunkSize + 20] ^= 1;
    await sealed.writeAsBytes(bad, flush: true);
  }

  Future<void> noRepairFiles() async {
    expect(
      await (await cache.folder(
        file,
      )).list().where((item) => item.path.endsWith('.repair')).toList(),
      isEmpty,
    );
  }

  test(
    'Playback materializes verified media once, preserves existing destinations and deletes bad partial plaintext',
    () async {
      final output = File('${root.path}/playback.mov');
      await cache.materialize(file, output);
      expect(cache.reads, 1);
      expect(await output.readAsBytes(), original);
      await expectLater(cache.materialize(file, output), throwsStateError);
      expect(await output.readAsBytes(), original);
      await output.delete();
      await damage();
      await expectLater(
        cache.materialize(file, output),
        throwsA(isA<LocalMediaUnavailable>()),
      );
      expect(await output.exists(), false);
      final wrongDigest = FileAttachment.fromJson({
        ...file.toJson(),
        'sha256': '0' * 64,
      });
      await sealed.writeAsBytes(ciphertext);
      await expectLater(
        cache.materialize(wrongDigest, output),
        throwsA(isA<LocalMediaUnavailable>()),
      );
      expect(await output.exists(), false);
      await sealed.delete();
      await expectLater(
        cache.materialize(file, output),
        throwsA(isA<LocalMediaUnavailable>()),
      );
      expect(await output.exists(), false);
    },
  );

  test(
    'A corrupt sealed cache repairs only damaged chunks and shares concurrent downloads',
    () async {
      await damage();
      final first = transfer.download(file), second = transfer.download(file);
      expect(identical(first, second), true);
      await Future.wait([first, second]);
      expect(remote.requested, [1]);
      expect(await sealed.readAsBytes(), ciphertext);
      expect(await cache.bytes(file), original);
      await transfer.download(file);
      expect(remote.requested, [1]);
      await noRepairFiles();
    },
  );

  test(
    'A failed repair keeps the old ciphertext, deletes partial repair and can retry',
    () async {
      await damage();
      final damaged = await sealed.readAsBytes(),
          goodRemote = remote.chunks[1]!;
      final tampered = base64Decode(goodRemote)..[20] ^= 1;
      remote.chunks[1] = base64Encode(tampered);
      await expectLater(transfer.download(file), throwsA(anything));
      expect(await sealed.readAsBytes(), damaged);
      await noRepairFiles();
      remote.chunks[1] = goodRemote;
      await transfer.download(file);
      expect(await cache.bytes(file), original);
      await noRepairFiles();
    },
  );

  test(
    'Pausing during repair does not publish an incomplete replacement; resume succeeds',
    () async {
      await damage();
      final damaged = await sealed.readAsBytes();
      remote.gate = Completer<void>();
      remote.started = Completer<void>();
      final waiting = transfer.download(file);
      final result = expectLater(waiting, throwsA(isA<TransferPaused>()));
      await remote.started!.future;
      transfer.pause(file.id);
      remote.gate!.complete();
      await result;
      expect(await sealed.readAsBytes(), damaged);
      await noRepairFiles();
      transfer.resume(file.id);
      await transfer.download(file);
      expect(await cache.bytes(file), original);
    },
  );

  test(
    'Truncated sealed cache redownloads and verifies the complete original',
    () async {
      await sealed.writeAsBytes(ciphertext.take(1000).toList());
      await transfer.download(file);
      expect(remote.requested, [0, 1, 2]);
      expect(await cache.bytes(file), original);
      await noRepairFiles();
    },
  );
}
