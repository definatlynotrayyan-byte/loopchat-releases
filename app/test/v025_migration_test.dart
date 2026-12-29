import 'dart:convert';
import 'dart:io';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/account.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/platform/vault.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'REAL encrypted v3 additive upgrade: exact backup, identity, drafts, messages and failure recovery',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'loopchat-v025-migration-',
      );
      try {
        final identity = DeviceIdentity.generate(),
            credentials = AccountCredentials(
              DeviceIdentity.generate(),
              randomBytes(32),
            );
        final cipher = AesGcm.with256bits();
        final vault = await EncryptedVault.openAccount(
          credentials,
          supportDirectory: directory,
        );
        vault.profileName = 'Synthetic saved account';
        vault.social.drafts[identity.id] = 'An unfinished message';
        vault.messages.add(
          ChatMessage(
            id: randomId(),
            peerId: identity.id,
            senderId: credentials.identity.id,
            text: 'Synthetic historical message',
            timestamp: 1770000000000,
          ),
        );
        await vault.save();
        final file = File(vault.storagePath),
            original = await file.readAsBytes();
        final plain = await cipher.decrypt(
          SecretBox.fromConcatenation(original, nonceLength: 12, macLength: 16),
          secretKey: SecretKey(credentials.storageKey),
          aad: utf8.encode('LoopChat vault v3'),
        );
        final old = jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
        old['experienceVersion'] = '0.22.2';
        old.remove('stickers');
        final encrypted = await cipher.encrypt(
          utf8.encode(jsonEncode(old)),
          secretKey: SecretKey(credentials.storageKey),
          aad: utf8.encode('LoopChat vault v3'),
        );
        await file.writeAsBytes(encrypted.concatenation(), flush: true);
        final upgraded = await EncryptedVault.openAccount(
          credentials,
          supportDirectory: directory,
        );
        expect(upgraded.identity.id, credentials.identity.id);
        expect(upgraded.social.drafts[identity.id], 'An unfinished message');
        expect(upgraded.messages.single.text, 'Synthetic historical message');
        expect(upgraded.stickers.packs, isEmpty);
        expect(
          await File('${file.path}.pre-v025-backup').readAsBytes(),
          encrypted.concatenation(),
        );
        await upgraded.save();
        final good = await file.readAsBytes();
        final bad = List<int>.from(good);
        bad[14] ^= 1;
        await file.writeAsBytes(bad);
        await expectLater(
          EncryptedVault.openAccount(credentials, supportDirectory: directory),
          throwsA(anything),
        );
        expect(await file.readAsBytes(), bad);
        await file.writeAsBytes(good);
        expect(
          (await EncryptedVault.openAccount(
            credentials,
            supportDirectory: directory,
          )).messages.single.id,
          upgraded.messages.single.id,
        );
      } finally {
        if (!directory.absolute.path.startsWith(
          '${Directory.systemTemp.absolute.path}${Platform.pathSeparator}loopchat-v025-migration-',
        )) {
          throw StateError('Unsafe migration test cleanup');
        }
        await directory.delete(recursive: true);
      }
    },
  );
}
