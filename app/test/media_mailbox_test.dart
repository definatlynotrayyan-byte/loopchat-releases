import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/profile.dart';
import 'package:loopchat/core/social.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/media_mail.dart';
import 'package:loopchat/platform/mailbox_engine.dart';
import 'package:loopchat/platform/online_directory.dart';
import 'mailbox_test.dart' show TestDirectory;

class PausedMediaDirectory extends TestDirectory {
  bool paused = true;
  int uploads = 0;
  PausedMediaDirectory(super.identity, super.rows);
  @override
  Future<Map<String, dynamic>> call(String action, Map<String, dynamic> data) {
    if (action == 'mail-send' &&
        data['kind'] == 'media' &&
        paused &&
        uploads >= 5) {
      throw OnlineServiceException(429, 'Simulated temporary transfer pause');
    }
    if (action == 'mail-send' && data['kind'] == 'media') uploads++;
    return super.call(action, data);
  }
}

void main() {
  late DeviceIdentity alice, bob;
  setUpAll(() {
    alice = DeviceIdentity.generate();
    bob = DeviceIdentity.generate();
  });
  MediaAsset image(int length) {
    final bytes = Uint8List(length);
    bytes.setRange(0, 8, [137, 80, 78, 71, 13, 10, 26, 10]);
    for (var index = 8; index < length; index++) {
      bytes[index] = index % 251;
    }
    return MediaAsset('synthetic.png', bytes);
  }

  MemoryChatStore trusted(DeviceIdentity local, DeviceIdentity peer) =>
      MemoryChatStore()
        ..friends[peer.id] = Friend(
          peer.id,
          'Synthetic friend',
          peer.certificate,
        )
        ..social.permissions[peer.id] = DmPermission.accepted;
  MailboxEngine engine(
    MemoryChatStore store,
    DeviceIdentity identity,
    TestDirectory directory,
  ) => MailboxEngine(
    store,
    identity,
    directory,
    received: (_) {},
    changed: () {},
    live: (_) => false,
  );

  test(
    'REAL JWE / SIMULATED devices: full 2 MiB image reaches an absent recipient after sender closes',
    () async {
      final rows = <String, List<Map<String, dynamic>>>{};
      final sa = trusted(alice, bob),
          sb = trusted(bob, alice),
          asset = image(MediaAsset.maxBytes);
      final message = ChatMessage(
        id: randomId(),
        peerId: bob.id,
        senderId: alice.id,
        text: 'For when you return',
        timestamp: 100,
        media: asset,
      );
      sa.messages.add(message);
      final a = engine(sa, alice, TestDirectory(alice, rows));
      await a.sync();
      expect(message.delivery, Delivery.sent);
      expect(message.mediaMailboxPart, 129);
      expect(rows[bob.id], hasLength(129));
      await a.close();
      final b = engine(sb, bob, TestDirectory(bob, rows));
      await b.sync();
      expect(sb.messages.single.media!.bytes, asset.bytes);
      expect(sb.social.mediaInbox, isEmpty);
      await b.close();
      final returning = engine(sa, alice, TestDirectory(alice, rows));
      await returning.sync();
      expect(message.delivery, Delivery.delivered);
      expect(sb.messages, hasLength(1));
      await returning.close();
    },
    // This legacy compatibility fixture signs and decrypts 129 RSA envelopes.
    // It verifies durable data, rather than measuring normal file-transfer latency.
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'REAL JWE / SIMULATED restart: interrupted transfer resumes saved encrypted fragments and original envelope',
    () async {
      final rows = <String, List<Map<String, dynamic>>>{};
      final sa = trusted(alice, bob),
          sb = trusted(bob, alice),
          asset = image(150000);
      final original = ChatMessage(
        id: randomId(),
        peerId: bob.id,
        senderId: alice.id,
        text: 'Interrupted photo',
        timestamp: 100,
        media: asset,
      );
      sa.messages.add(original);
      final directory = PausedMediaDirectory(alice, rows);
      final a = engine(sa, alice, directory),
          b = engine(sb, bob, TestDirectory(bob, rows));
      await a.sync();
      await b.sync();
      expect(original.delivery, Delivery.pending);
      expect(sb.messages, isEmpty);
      expect(sb.social.mediaInbox, hasLength(1));
      sb.social = SocialState.fromJson(
        jsonDecode(jsonEncode(sb.social.toJson())),
      );
      final resumed = ChatMessage.fromJson(
        jsonDecode(jsonEncode(original.toJson())),
      );
      sa.messages
        ..clear()
        ..add(resumed);
      await a.close();
      await b.close();
      directory.paused = false;
      final restarted = engine(sa, alice, directory),
          receiver = engine(sb, bob, TestDirectory(bob, rows));
      await restarted.sync();
      await receiver.sync();
      await restarted.sync();
      expect(resumed.delivery, Delivery.delivered);
      expect(sb.messages.single.media!.bytes, asset.bytes);
      expect(directory.uploads, MediaMail.parts(asset) + 1);
      await restarted.close();
      await receiver.close();
    },
  );

  test(
    'Authenticated fragments reject substitution, unsafe names and excess incoming transfers',
    () {
      final inbox = <String, Map<String, dynamic>>{};
      final asset = image(17000),
          message = ChatMessage(
            id: randomId(),
            peerId: bob.id,
            senderId: alice.id,
            text: 'Integrity',
            timestamp: 100,
            media: asset,
          );
      final record = {
        'id': message.id,
        'type': 'message',
        'text': message.text,
        'time': 100,
        'reply': null,
        'group': null,
      };
      Map<String, dynamic> packet(int index) => {
        ...MediaMail.packet(alice.id, message, index, record),
        'v': 1,
        'from': alice.id,
        'to': bob.id,
      };
      MediaMail.receive(inbox, alice.id, packet(0), (record, hash) {});
      MediaMail.receive(inbox, alice.id, packet(1), (record, hash) {});
      final corrupt = packet(2), bytes = base64Decode(corrupt['data']);
      bytes[0] ^= 1;
      corrupt['data'] = base64Encode(bytes);
      expect(
        () => MediaMail.receive(inbox, alice.id, corrupt, (record, hash) {}),
        throwsFormatException,
      );
      final malicious = packet(0)
        ..['asset'] = {
          'hash': asset.id,
          'name': '../bad.png',
          'mime': asset.mime,
          'length': asset.bytes.length,
        };
      expect(
        () => MediaMail.receive({}, alice.id, malicious, (record, hash) {}),
        throwsFormatException,
      );
      expect(() => MediaMail.restore({'bad': {}}), throwsFormatException);
      for (var index = 0; index < 7; index++) {
        final nextId = randomId();
        final next = packet(0)
          ..['message'] = nextId
          ..['record'] = {...record, 'id': nextId}
          ..['id'] = MediaMail.packetId(alice.id, nextId, asset.id, 0);
        MediaMail.receive(inbox, alice.id, next, (record, hash) {});
      }
      final excessId = randomId();
      final excess = packet(0)
        ..['message'] = excessId
        ..['record'] = {...record, 'id': excessId}
        ..['id'] = MediaMail.packetId(alice.id, excessId, asset.id, 0);
      expect(
        () => MediaMail.receive(inbox, alice.id, excess, (record, hash) {}),
        throwsFormatException,
      );
    },
  );
}
