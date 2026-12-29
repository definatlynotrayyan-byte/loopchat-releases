import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/file_attachment.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/local_media_cache.dart';
import 'package:loopchat/platform/file_transfers.dart';
import 'v025_files_test.dart' show ChunkDirectory;

class _Directory extends ChunkDirectory {
  final bool batches;
  final puts = <int>[];
  int gets = 0;
  void Function()? afterPut;
  String? malformed;
  _Directory(DeviceIdentity identity, {this.batches = true})
    : super(identity, {}, {});
  @override
  Future<Map<String, dynamic>> call(
    String action,
    Map<String, dynamic> data,
  ) async {
    if (action == 'file-open') {
      return {...await super.call(action, data), if (batches) 'batchSize': 4};
    }
    if (action == 'file-put') {
      final rows = data['chunks'] as List? ?? [data];
      puts.add(rows.length);
      Map<String, dynamic>? result;
      for (final row in rows) {
        result = await super.call(action, {
          'id': data['id'],
          ...Map<String, dynamic>.from(row),
        });
      }
      afterPut?.call();
      return result!;
    }
    if (action == 'file-get') {
      gets++;
      if (!batches) return super.call(action, data);
      final start = data['index'] as int;
      final rows = <Map<String, dynamic>>[];
      for (var i = start; i < start + 4 && i < chunks.length; i++) {
        rows.add(await super.call(action, {'index': i}));
      }
      if (malformed == 'reorder') {
        return {'chunks': rows.reversed.toList(), 'next': start + rows.length};
      }
      if (malformed == 'oversize') rows.add(rows.first);
      if (malformed == 'tamper') {
        final bytes = base64Decode(rows.first['data'])..[0] ^= 1;
        rows.first['data'] = base64Encode(bytes);
      }
      return {'chunks': rows, 'next': start + rows.length};
    }
    return super.call(action, data);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temporary;
  late Directory senderRoot;
  late FileAttachment file;
  late Uint8List bytes;
  late DeviceIdentity identity;
  setUpAll(() => identity = DeviceIdentity.generate());
  setUp(() async {
    temporary = await Directory.systemTemp.createTemp(
      'loopchat-transfer-batch-',
    );
    senderRoot = Directory('${temporary.path}/sender');
    bytes = Uint8List(1024 * 1024 + 17);
    for (var i = 0; i < bytes.length; i++) {
      bytes[i] = i % 251;
    }
    file = await LocalMediaCache(
      () async => senderRoot,
    ).importBytes(bytes, 'photo.png');
  });
  tearDown(() async => temporary.delete(recursive: true));

  for (final batches in [false, true]) {
    test(
      'REAL AES/disk + SIMULATED cloud: ${batches ? 'batched' : 'legacy'} transfers preserve exact bytes and bounded requests',
      () async {
        final directory = _Directory(identity, batches: batches);
        final sender = FileTransfers(directory, root: () async => senderRoot);
        final receivedRoot = Directory('${temporary.path}/received');
        final receiver = FileTransfers(
          directory,
          root: () async => receivedRoot,
        );
        final previewRoot = Directory('${temporary.path}/no-preview-cache');
        final preview = FileTransfers(directory, root: () async => previewRoot);
        try {
          await sender.upload(file, [DeviceIdentity.generate().id]);
          final calls = batches ? (file.chunks + 3) ~/ 4 : file.chunks;
          expect(directory.puts, hasLength(calls));
          expect(
            directory.puts.every((size) => size <= (batches ? 4 : 1)),
            true,
          );
          expect(directory.complete, true);
          await receiver.download(file);
          expect(directory.gets, calls);
          expect(
            await LocalMediaCache(() async => receivedRoot).bytes(file),
            bytes,
          );
          directory.gets = 0;
          expect(await preview.imagePreview(file), bytes);
          expect(directory.gets, calls);
          expect(await previewRoot.exists(), false);
        } finally {
          sender.close();
          receiver.close();
          preview.close();
          directory.close();
        }
      },
    );
  }

  test(
    'Failed batch resumes at the durable chunk; pause prevents commit and later resumes',
    () async {
      final directory = _Directory(identity)..interruptAt = 2;
      final first = FileTransfers(directory, root: () async => senderRoot);
      final restored = FileTransfers(directory, root: () async => senderRoot);
      try {
        await expectLater(first.upload(file, ['b' * 64]), throwsStateError);
        expect(directory.chunks.length, 2);
        final checkpoint = Map<int, String>.from(directory.chunks);
        expect(directory.complete, false);
        first.close();
        directory.interruptAt = null;
        directory.afterPut = () => restored.pause(file.id);
        await expectLater(
          restored.upload(file, ['b' * 64]),
          throwsA(isA<TransferPaused>()),
        );
        expect(directory.complete, false);
        expect(directory.chunks.length, 6);
        for (final entry in checkpoint.entries) {
          expect(directory.chunks[entry.key], entry.value);
        }
        directory.afterPut = null;
        restored.resume(file.id);
        await restored.upload(file, ['b' * 64]);
        expect(directory.chunks.length, file.chunks);
        expect(directory.complete, true);
      } finally {
        first.close();
        restored.close();
        directory.close();
      }
    },
  );

  test(
    'Reordered, oversized and tampered download batches never produce a preview',
    () async {
      final directory = _Directory(identity);
      final sender = FileTransfers(directory, root: () async => senderRoot);
      final previewRoot = Directory('${temporary.path}/no-preview-cache');
      final preview = FileTransfers(directory, root: () async => previewRoot);
      try {
        await sender.upload(file, ['b' * 64]);
        for (final malformed in ['reorder', 'oversize', 'tamper']) {
          directory.malformed = malformed;
          await expectLater(preview.imagePreview(file), throwsA(anything));
          expect(await previewRoot.exists(), false);
        }
      } finally {
        sender.close();
        preview.close();
        directory.close();
      }
    },
  );
}
