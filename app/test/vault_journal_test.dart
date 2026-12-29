import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/account.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/platform/vault.dart';

void main() {
  late AccountCredentials credentials;
  late Directory directory;
  late EncryptedVault vault;
  setUpAll(
    () => credentials = AccountCredentials(
      DeviceIdentity.generate(),
      randomBytes(32),
    ),
  );
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('loopchat-journal-test-');
    vault = await EncryptedVault.openAccount(
      credentials,
      supportDirectory: directory,
    );
    vault.profileName = 'Synthetic journal account';
    await vault.save();
  });
  tearDown(() async {
    // Every test owns this randomly created, isolated temporary directory.
    await directory.delete(recursive: true);
  });
  Future<EncryptedVault> reopen([Directory? root]) =>
      EncryptedVault.openAccount(
        credentials,
        supportDirectory: root ?? directory,
        requireExisting: true,
      );
  Future<List<File>> records() async =>
      (await Directory('${vault.storagePath}.journal')
            .list()
            .where((e) => e is File && e.path.endsWith('.enc'))
            .cast<File>()
            .toList())
        ..sort((a, b) => a.path.compareTo(b.path));
  ChatMessage message(String text) => ChatMessage(
    id: randomId(),
    peerId: credentials.identity.id,
    senderId: credentials.identity.id,
    text: text,
    timestamp: 1770000000000,
  );

  test(
    'REAL AES: restart without checkpoint preserves append/edit/delete, receipts, drafts and original times',
    () async {
      final first = message('private delta content'),
          second = message('second');
      vault.messages.addAll([first, second]);
      vault.social.drafts['chat'] = 'private draft';
      await vault.save();
      first.delivery = Delivery.delivered;
      first.text = 'edited private delta';
      first.reactions['👍'] = {credentials.identity.id};
      vault.messages.remove(second);
      vault.social.drafts.remove('chat');
      await vault.save();
      final restored = await reopen();
      expect(restored.messages.single.text, first.text);
      expect(restored.messages.single.timestamp, first.timestamp);
      expect(restored.messages.single.delivery, Delivery.delivered);
      expect(restored.messages.single.reactions, first.reactions);
      expect(restored.social.drafts, isEmpty);
      expect(restored.identity.id, credentials.identity.id);
      final parts = await records();
      expect(parts, hasLength(2));
      for (final part in parts) {
        expect(
          latin1.decode(await part.readAsBytes()),
          isNot(contains('private')),
        );
      }
      await vault.eraseLocalData(eraseLegacyKeys: false);
      expect(await Directory('${vault.storagePath}.journal').exists(), isFalse);
      expect(await File(vault.storagePath).exists(), isFalse);
    },
  );

  test(
    'REAL AES: export coalesced with a newer save is self-contained and unchanged backup bytes are stable',
    () async {
      vault.social.drafts['chat'] = 'first change';
      final first = vault.save();
      vault.social.drafts['chat'] = 'backup boundary';
      final exported = vault.encryptedBackup();
      vault.social.drafts['chat'] = 'newer coalesced change';
      final last = vault.save();
      await Future.wait([first, last]);
      final bytes = await exported;
      final target = await directory.createTemp('restore-');
      await File(
        '${target.path}${Platform.pathSeparator}loopchat-v3.enc',
      ).writeAsBytes(bytes);
      expect(
        (await reopen(target)).social.drafts['chat'],
        'newer coalesced change',
      );
      expect(await vault.encryptedBackup(), bytes);
      expect(await records(), isEmpty);
    },
  );

  test(
    'REAL AES: tampered committed delta fails closed without replacing either encrypted file',
    () async {
      vault.messages.add(message('must survive'));
      await vault.save();
      final part = (await records()).single;
      final good = await part.readAsBytes(), bad = [...good];
      bad[15] ^= 1;
      await part.writeAsBytes(bad, flush: true);
      await expectLater(reopen(), throwsA(anything));
      expect(await part.readAsBytes(), bad);
      await part.writeAsBytes(good);
      expect((await reopen()).messages.single.text, 'must survive');
    },
  );

  test(
    'REAL AES: missing/reordered committed records fail closed; uncommitted temp files are ignored',
    () async {
      vault.privateNote = 'one';
      await vault.save();
      vault.privateNote = 'two';
      await vault.save();
      final parts = await records();
      await File(
        '${parts.last.path}.tmp',
      ).writeAsString('interrupted uncommitted write');
      expect((await reopen()).privateNote, 'two');
      final bytes = await parts.first.readAsBytes();
      await parts.first.delete();
      await expectLater(reopen(), throwsFormatException);
      await parts.first.writeAsBytes(bytes);
      final second = await parts.last.readAsBytes();
      await parts.last.writeAsBytes(
        bytes,
      ); // Valid MAC, wrong authenticated sequence.
      await expectLater(reopen(), throwsA(anything));
      await parts.last.writeAsBytes(second);
      expect((await reopen()).privateNote, 'two');
    },
  );

  test(
    'Failed delta commit retains prior durable state and the next successful save has no sequence gap',
    () async {
      final blocker = File('${vault.storagePath}.journal');
      await blocker.writeAsString('owned test fixture');
      vault.privateNote = 'not committed';
      await expectLater(vault.save(), throwsA(isA<FileSystemException>()));
      expect((await reopen()).privateNote, isEmpty);
      await blocker.delete();
      vault.privateNote = 'recovered';
      await vault.save();
      expect((await reopen()).privateNote, 'recovered');
    },
  );

  test(
    'REAL AES: bounded journal compaction and subsequent restart preserve the latest state',
    () async {
      for (var i = 0; i < 260; i++) {
        vault.social.drafts['chat'] = 'draft $i';
        await vault.save();
      }
      expect((await reopen()).social.drafts['chat'], 'draft 259');
      expect((await records()).length, lessThan(256));
      final saved = await vault.encryptedBackup();
      expect(saved, isNotEmpty);
      expect(await records(), isEmpty);
    },
  );
}
