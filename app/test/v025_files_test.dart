import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart' as hash;
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/file_attachment.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/social.dart';
import 'package:loopchat/platform/file_transfers.dart';
import 'package:loopchat/platform/mailbox_engine.dart';
import 'mailbox_test.dart' show TestDirectory;

class ChunkDirectory extends TestDirectory {
  final Map<int, String> chunks;
  bool complete = false;
  int? interruptAt;
  ChunkDirectory(super.identity, super.rows, this.chunks);
  @override
  Future<Map<String, dynamic>> call(
    String action,
    Map<String, dynamic> data,
  ) async {
    switch (action) {
      case 'file-open':
        return {'next': chunks.length, 'complete': complete};
      case 'file-put':
        if (data['index'] == interruptAt) {
          throw StateError('SIMULATED network interruption');
        }
        chunks[data['index']] = data['data'];
        return {'next': chunks.length};
      case 'file-commit':
        complete = true;
        return {'ok': true};
      case 'file-get':
        return {'index': data['index'], 'data': chunks[data['index']]};
      default:
        return super.call(action, data);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'REAL AES-GCM: chunk index, manifest and bytes authenticated; unsafe names rejected; protocol permits GiB files',
    () async {
      final file = FileAttachment(
        id: randomId(),
        name: 'Game.apk',
        bytes: 65537,
        sha256: 'a' * 64,
        key: base64Encode(randomBytes(32)),
        nonce: base64Encode(randomBytes(8)),
      );
      final encrypted = await file.encrypt(0, Uint8List(65536));
      expect(await file.decrypt(0, encrypted), hasLength(65536));
      encrypted[0] ^= 1;
      await expectLater(file.decrypt(0, encrypted), throwsA(anything));
      final changed = FileAttachment.fromJson({
        ...file.toJson(),
        'id': randomId(),
      });
      await expectLater(changed.decrypt(0, encrypted), throwsA(anything));
      for (final name in [
        '../keys',
        '..',
        'a\\b.exe',
        'x\u202ey.apk',
        'x\n.txt',
      ]) {
        expect(
          () => FileAttachment.fromJson({...file.toJson(), 'name': name}),
          throwsFormatException,
        );
      }
      expect(file.executable, true);
      expect(
        FileAttachment.fromJson({
          ...file.toJson(),
          'bytes': 2 * 1024 * 1024 * 1024,
        }).chunks,
        32768,
      );
      expect(
        () => FileAttachment.fromJson({...file.toJson(), 'extra': true}),
        throwsFormatException,
      );
    },
  );
  for (final size in [1024 * 1024, 20 * 1024 * 1024]) {
    test(
      'REAL encrypted streaming ${size ~/ (1024 * 1024)} MiB / SIMULATED backend: restart, resume and delayed recipient, plaintext hash verified',
      () async {
        final temporary = await Directory.systemTemp.createTemp(
          'loopchat-file-test-',
        );
        try {
          final senderRoot = Directory('${temporary.path}/sender'),
              receiverRoot = Directory('${temporary.path}/receiver');
          final input = File('${temporary.path}/sample.zip');
          final output = input.openWrite();
          for (var n = 0; n < size ~/ 65536; n++) {
            output.add(Uint8List(65536)..fillRange(0, 65536, n % 256));
          }
          await output.close();
          final file = await FileTransfers.stage(
            input,
            root: () async => senderRoot,
          );
          final sender = DeviceIdentity.generate(),
              recipient = DeviceIdentity.generate();
          final rows = <String, List<Map<String, dynamic>>>{},
              chunks = <int, String>{};
          final service = ChunkDirectory(sender, rows, chunks)..interruptAt = 3;
          final first = FileTransfers(service, root: () async => senderRoot);
          await expectLater(
            first.upload(file, [recipient.id]),
            throwsStateError,
          );
          expect(chunks, hasLength(3));
          first.close();
          final restored = FileAttachment.fromJson(file.toJson());
          service.interruptAt = null;
          final resumed = FileTransfers(service, root: () async => senderRoot);
          await resumed.upload(restored, [recipient.id]);
          expect(chunks, hasLength(file.chunks));
          expect(service.complete, true);
          // No receiver process exists while the entire upload is accepted.
          final store = MemoryChatStore();
          store.friends[recipient.id] = Friend(
            recipient.id,
            'Recipient',
            recipient.certificate,
          );
          final message = ChatMessage(
            id: randomId(),
            peerId: recipient.id,
            senderId: sender.id,
            text: 'A file for later',
            timestamp: 1770000000000,
            file: file,
            fileUploaded: true,
          );
          store.messages.add(message);
          final sending = MailboxEngine(
            store,
            sender,
            service,
            live: (_) => false,
            received: (_) {},
            changed: () {},
          );
          await sending.sync();
          expect(message.delivery, Delivery.sent);
          await sending.close();
          resumed.close();
          final receivingStore = MemoryChatStore();
          receivingStore.friends[sender.id] = Friend(
            sender.id,
            'Sender',
            sender.certificate,
          );
          receivingStore.social.permissions[sender.id] = DmPermission.accepted;
          final receiverService = ChunkDirectory(recipient, rows, chunks);
          final receiving = MailboxEngine(
            receivingStore,
            recipient,
            receiverService,
            live: (_) => false,
            received: (_) {},
            changed: () {},
          );
          await receiving.sync();
          await receiving.sync();
          expect(receivingStore.messages, hasLength(1));
          expect(receivingStore.messages.single.timestamp, message.timestamp);
          expect(
            receivingStore.messages.single.file!.fingerprint,
            file.fingerprint,
          );
          final download = FileTransfers(
            receiverService,
            root: () async => receiverRoot,
          );
          await download.download(receivingStore.messages.single.file!);
          final saved = File('${temporary.path}/received.zip');
          await download.save(file, saved);
          expect(
            (await hash.sha256.bind(saved.openRead()).first).toString(),
            file.sha256,
          );
          final local = File('${receiverRoot.path}/${file.id}/0.chunk');
          final bad = await local.readAsBytes();
          bad[0] ^= 1;
          await local.writeAsBytes(bad);
          await expectLater(
            download.save(file, File('${temporary.path}/tampered.zip')),
            throwsA(anything),
          );
          expect(await File('${temporary.path}/tampered.zip').exists(), false);
          await receiving.close();
          download.close();
          service.close();
          receiverService.close();
        } finally {
          if (!temporary.absolute.path.startsWith(
            '${Directory.systemTemp.absolute.path}${Platform.pathSeparator}',
          )) {
            throw StateError('Unsafe test cleanup');
          }
          await temporary.delete(recursive: true);
        }
      },
      timeout: const Timeout(Duration(minutes: 3)),
    );
  }
}
