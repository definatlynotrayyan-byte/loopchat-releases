import 'dart:convert';
import 'dart:typed_data';
import 'package:basic_utils/basic_utils.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/mailbox_crypto.dart';
import 'package:loopchat/platform/online_directory.dart';

void main() {
  late DeviceIdentity alice, bob, attacker;
  setUpAll(
    () => {
      alice = DeviceIdentity.generate(),
      bob = DeviceIdentity.generate(),
      attacker = DeviceIdentity.generate(),
    },
  );
  Map<String, dynamic> proof(
    DeviceIdentity identity,
    String action,
    Map<String, dynamic> data,
  ) {
    final nonce = randomId(), payload = jsonEncode(data);
    return {
      'certificate': identity.certificate,
      'nonce': nonce,
      'payload': payload,
      'signature': base64Encode(
        CryptoUtils.rsaSign(
          CryptoUtils.rsaPrivateKeyFromPem(identity.privateKey),
          Uint8List.fromList(
            utf8.encode(
              'LoopChat directory v1\n$nonce\n/v2/directory/$action\n$payload',
            ),
          ),
        ),
      ),
    };
  }

  Map<String, dynamic> accepted() {
    final id = randomId();
    return {
      'id': id,
      'username': 'alice',
      'identity': alice.id,
      'incoming': true,
      'status': 'accepted',
      'room': randomId(),
      'key': randomId(),
      'host': false,
      'requestProof': proof(alice, 'request', {
        'id': id,
        'username': 'bob',
        'fromUsername': 'alice',
        'identity': bob.id,
      }),
      'acceptProof': proof(bob, 'decide', {
        'id': id,
        'decision': 'accept',
        'from': alice.id,
        'to': bob.id,
      }),
    };
  }

  final server = Uri.parse('wss://relay.example');
  test(
    'REAL RSA worker: concurrent HTTP authentication retains nonce/action/payload bindings beside message encryption',
    () async {
      final pendingPacket = MailboxCrypto.seal(alice, bob.certificate, {
        'id': randomId(),
        'text': 'Queued beside authentication',
      });
      await Future.wait([
        for (var i = 0; i < 8; i++)
          (() async {
            final nonce = randomId(), payload = jsonEncode({'request': i});
            final signature = await MailboxCrypto.signDirectoryRequest(
              alice,
              nonce,
              '/v2/directory/request',
              payload,
            );
            final signed = {
              'certificate': alice.certificate,
              'nonce': nonce,
              'payload': payload,
              'signature': signature,
            };
            expect(verifyDirectoryProof(signed, 'request', alice.id), {
              'request': i,
            });
            for (final forged in [
              {...signed, 'nonce': randomId()},
              {...signed, 'payload': '{}'},
            ]) {
              expect(
                () => verifyDirectoryProof(forged, 'request', alice.id),
                throwsFormatException,
              );
            }
            expect(
              () => verifyDirectoryProof(signed, 'decide', alice.id),
              throwsFormatException,
            );
          })(),
      ]);
      final packet = await MailboxCrypto.open(
        bob,
        alice.certificate,
        await pendingPacket,
      );
      expect(packet['text'], 'Queued beside authentication');
    },
  );
  test(
    'REAL RSA: both signed approvals bind the exact request, recipient and pinned peer',
    () {
      final data = accepted();
      final row = OnlineFriendRequest.parse(data, server, bob.id, 'bob');
      expect(row.invite!.expectedIdentity, alice.id);
      expect(row.invite!.directoryApproved, isTrue);
    },
  );
  test(
    'REAL RSA: relay cannot forge acceptance, switch accounts, swap peer keys or replay approval for another request',
    () {
      var data = accepted();
      data['acceptProof'] = proof(attacker, 'decide', {
        'id': data['id'],
        'decision': 'accept',
        'from': alice.id,
        'to': bob.id,
      });
      expect(
        () => OnlineFriendRequest.parse(data, server, bob.id, 'bob'),
        throwsFormatException,
      );
      data = accepted();
      expect(
        () => OnlineFriendRequest.parse(data, server, attacker.id, 'bob'),
        throwsFormatException,
      );
      data = accepted();
      data['identity'] = attacker.id;
      expect(
        () => OnlineFriendRequest.parse(data, server, bob.id, 'bob'),
        throwsFormatException,
      );
      data = accepted();
      data['id'] = randomId();
      expect(
        () => OnlineFriendRequest.parse(data, server, bob.id, 'bob'),
        throwsFormatException,
      );
      data = accepted();
      (data['acceptProof'] as Map)['payload'] = '{}';
      expect(
        () => OnlineFriendRequest.parse(data, server, bob.id, 'bob'),
        throwsFormatException,
      );
    },
  );
}
