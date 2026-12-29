import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/framing.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/reliable_link.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/secure_channel.dart';
import 'package:loopchat/core/session.dart';
import 'package:loopchat/core/store.dart';
import 'support/memory_link.dart';

class FailOnceStore extends MemoryChatStore {
  bool failNext = false;
  @override
  Future<void> save() async {
    if (failNext) {
      failNext = false;
      throw StateError('Simulated disk failure');
    }
  }
}

Future<void> until(bool Function() condition) async {
  final end = DateTime.now().add(const Duration(seconds: 8));
  while (!condition()) {
    if (DateTime.now().isAfter(end)) {
      throw TimeoutException('Protocol condition did not become true');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  late DeviceIdentity alice, bob, attacker;
  setUpAll(() {
    alice = DeviceIdentity.generate();
    bob = DeviceIdentity.generate();
    attacker = DeviceIdentity.generate();
  });

  test(
    'SIMULATION: MTU 20 fragmentation round trip and malformed input rejection',
    () {
      final bytes = Uint8List.fromList(List.generate(1024, (i) => i % 256));
      final fragments = FragmentAssembler.split(bytes, 20, 77);
      final assembler = FragmentAssembler();
      Uint8List? result;
      for (final frame in fragments) {
        result = assembler.add(frame);
      }
      expect(result, bytes);
      expect(
        () => FragmentAssembler().add(Uint8List.fromList([3, 1])),
        throwsFormatException,
      );
      expect(
        () => FragmentAssembler().add(fragments[1]),
        throwsFormatException,
      );
      expect(
        () => FragmentAssembler.split(Uint8List(65537), 20, 1),
        throwsFormatException,
      );
      final modified = Uint8List.fromList(fragments[0]);
      ByteData.sublistView(modified).setUint16(7, 9000);
      expect(() => FragmentAssembler().add(modified), throwsFormatException);
    },
  );
  test('SIMULATION: fragmented TLS application records and length quota', () {
    final bytes = RecordDecoder.encode(utf8.encode('hello')),
        decoder = RecordDecoder();
    expect(decoder.add(bytes.sublist(0, 3)), isEmpty);
    expect(utf8.decode(decoder.add(bytes.sublist(3)).single), 'hello');
    expect(
      () => RecordDecoder().add([255, 255, 255, 255]),
      throwsFormatException,
    );
    expect(() => RecordDecoder.encode([]), throwsFormatException);
  });
  test('SIMULATION: fingerprint comparison detects identity substitution', () {
    final nonceA = randomId(), nonceB = randomId();
    expect(
      verificationCode(alice.id, nonceA, bob.id, nonceB),
      verificationCode(bob.id, nonceB, alice.id, nonceA),
    );
    expect(
      verificationCode(alice.id, nonceA, attacker.id, nonceB),
      isNot(verificationCode(alice.id, nonceA, bob.id, nonceB)),
    );
  });
  test(
    'SIMULATION: authenticated local storage rejects tampered ciphertext',
    () async {
      final cipher = AesGcm.with256bits(),
          key = await AesGcm.with256bits().newSecretKey();
      final box = await cipher.encrypt(
        utf8.encode('private message'),
        secretKey: key,
        aad: utf8.encode('LoopChat vault v3'),
      );
      final altered = box.concatenation();
      altered[14] ^= 1;
      expect(
        cipher.decrypt(
          SecretBox.fromConcatenation(altered, nonceLength: 12, macLength: 16),
          secretKey: key,
          aad: utf8.encode('LoopChat vault v3'),
        ),
        throwsA(isA<SecretBoxAuthenticationError>()),
      );
    },
  );

  group('actual TLS over SIMULATED radio', () {
    late MemoryChatStore sa, sb;
    late PeerSession a, b;
    late MemoryLink la, lb;
    Future<void> start() async {
      (la, lb) = MemoryLink.pair();
      a = PeerSession(la, alice, sa);
      b = PeerSession(lb, bob, sb);
      await Future.wait([a.start(requestFriend: true), b.start()]);
      await until(() => b.stage == FriendStage.incoming);
    }

    Future<void> approve() async {
      await b.accept();
      await until(() => a.stage == FriendStage.verifying);
      expect(a.code, b.code);
      await a.confirmCode(true);
      await b.confirmCode(true);
      await until(
        () => a.stage == FriendStage.trusted && b.stage == FriendStage.trusted,
      );
    }

    setUp(() {
      sa = MemoryChatStore()..profileName = 'Alice';
      sb = MemoryChatStore()..profileName = 'Bob';
    });
    tearDown(() async {
      await a.close();
      await b.close();
    });

    test(
      'approval alone or one-sided verification never saves friendship',
      () async {
        await start();
        expect(sa.friends, isEmpty);
        expect(sb.friends, isEmpty);
        await b.accept();
        await until(() => a.stage == FriendStage.verifying);
        expect(sa.friends, isEmpty);
        expect(sb.friends, isEmpty);
        await a.confirmCode(true);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(sa.friends, isEmpty);
        expect(sb.friends, isEmpty);
        await b.confirmCode(true);
        await until(() => sa.friends.isNotEmpty && sb.friends.isNotEmpty);
        expect(sa.friends.keys, [bob.id]);
        expect(sb.friends.keys, [alice.id]);
      },
    );
    test(
      'encrypted text exchange with authenticated receipt; plaintext absent on wire',
      () async {
        await start();
        await approve();
        final message = ChatMessage(
          id: randomId(),
          peerId: bob.id,
          senderId: alice.id,
          text: 'secret road trip message 🚗',
          timestamp: DateTime.now().millisecondsSinceEpoch,
        );
        sa.messages.add(message);
        await a.sendMessage(message);
        await until(() => message.delivery == Delivery.delivered);
        expect(sb.messages.single.text, message.text);
        final wire = la.captured.expand((p) => p).toList();
        expect(
          utf8.decode(wire, allowMalformed: true),
          isNot(contains(message.text)),
        );
        expect(a.roundTripMs, isNotNull);
      },
    );
    test(
      'failed friendship persistence never leaves a trusted in-memory identity',
      () async {
        final failing = FailOnceStore()..profileName = 'Alice';
        sa = failing;
        await start();
        await b.accept();
        await until(() => a.stage == FriendStage.verifying);
        await b.confirmCode(true);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        failing.failNext = true;
        await expectLater(a.confirmCode(true), throwsStateError);
        expect(sa.friends, isEmpty);
        expect(a.stage, FriendStage.closed);
      },
    );
    test(
      'receiver storage failure withholds receipt and leaves sender pending',
      () async {
        final failing = FailOnceStore()..profileName = 'Bob';
        sb = failing;
        await start();
        await approve();
        failing.failNext = true;
        final message = ChatMessage(
          id: randomId(),
          peerId: bob.id,
          senderId: alice.id,
          text: 'must persist before delivery',
          timestamp: 100,
        );
        sa.messages.add(message);
        await a.sendMessage(message);
        await until(
          () => a.stage == FriendStage.closed && b.stage == FriendStage.closed,
        );
        expect(message.delivery, Delivery.retrying);
        expect(sb.messages, isEmpty);
      },
    );
    test(
      'REGRESSION: failed vault write cannot retain a dead carrier',
      () async {
        final failing = FailOnceStore()..profileName = 'Alice';
        sa = failing;
        await start();
        await approve();
        await Future<void>.delayed(const Duration(milliseconds: 100));
        failing.failNext = true;
        await expectLater(a.close(), throwsStateError);
        expect(la.closed, true);
        expect(a.stage, FriendStage.closed);
      },
    );
    test('decline and block create no trust; block persists', () async {
      await start();
      await b.decline(block: true);
      await until(
        () => a.stage == FriendStage.declined || a.stage == FriendStage.closed,
      );
      expect(sa.friends, isEmpty);
      expect(sb.friends, isEmpty);
      expect(sb.blocked, contains(alice.id));
    });
    test('verification mismatch rejects and blocks identity', () async {
      await start();
      await b.accept();
      await until(() => a.stage == FriendStage.verifying);
      await a.confirmCode(false);
      expect(sa.friends, isEmpty);
      expect(sa.blocked, contains(bob.id));
    });
    test(
      'pre-verification attacker cannot send application messages',
      () async {
        await start();
        await a.channel.send({
          'type': 'message',
          'id': randomId(),
          'text': 'unauthorized',
          'time': 1,
        });
        await until(() => b.stage == FriendStage.closed);
        expect(sb.messages, isEmpty);
        expect(sb.friends, isEmpty);
      },
    );
    test(
      'duplicate message is idempotent and preserves original timestamp and reply',
      () async {
        await start();
        await approve();
        final message = ChatMessage(
          id: randomId(),
          peerId: bob.id,
          senderId: alice.id,
          text: 'queued earlier',
          timestamp: 123456789,
          replyTo: randomId(),
        );
        sa.messages.add(message);
        await a.sendMessage(message);
        await a.sendMessage(message);
        await until(() => message.delivery == Delivery.delivered);
        expect(sb.messages.length, 1);
        expect(sb.messages.single.timestamp, 123456789);
        expect(sb.messages.single.replyTo, message.replyTo);
      },
    );
    test('reused message id with different content is rejected', () async {
      await start();
      await approve();
      final id = randomId();
      final message = ChatMessage(
        id: id,
        peerId: bob.id,
        senderId: alice.id,
        text: 'original',
        timestamp: 100,
      );
      sa.messages.add(message);
      await a.sendMessage(message);
      await until(() => message.delivery == Delivery.delivered);
      await a.channel.send({
        'type': 'message',
        'id': id,
        'text': 'forged overwrite',
        'time': 100,
      });
      await until(() => b.stage == FriendStage.closed);
      expect(sb.messages.single.text, 'original');
    });
    test(
      'malformed encrypted record closes session without storing content',
      () async {
        await start();
        await approve();
        await a.channel.send({
          'type': 'message',
          'id': randomId(),
          'text': 42,
          'time': 'bad',
        });
        await until(() => b.stage == FriendStage.closed);
        expect(sb.messages, isEmpty);
      },
    );
    test('unauthorized group message is rejected', () async {
      await start();
      await approve();
      await a.channel.send({
        'type': 'message',
        'id': randomId(),
        'text': 'unknown group',
        'time': 100,
        'group': randomId(),
      });
      await until(() => b.stage == FriendStage.closed);
      expect(sb.messages, isEmpty);
    });
    test(
      'group invitation and independently encrypted group message',
      () async {
        await start();
        await approve();
        final group = ChatGroup(randomId(), alice.id, 'Road trip', [
          alice.id,
          bob.id,
        ]);
        sa.groups[group.id] = group;
        await a.sendGroup(group);
        await until(() => sb.groups.containsKey(group.id));
        final message = ChatMessage(
          id: randomId(),
          peerId: bob.id,
          senderId: alice.id,
          text: 'group hello',
          timestamp: 100,
          groupId: group.id,
        );
        sa.messages.add(message);
        await a.sendMessage(message);
        await until(() => message.delivery == Delivery.delivered);
        expect(sb.messages.single.groupId, group.id);
      },
    );
    test(
      'message ordering retains sender times when records arrive out of chronological order',
      () async {
        await start();
        await approve();
        for (final time in [300, 100, 200]) {
          final message = ChatMessage(
            id: randomId(),
            peerId: bob.id,
            senderId: alice.id,
            text: 'at $time',
            timestamp: time,
          );
          sa.messages.add(message);
          await a.sendMessage(message);
          await until(() => message.delivery == Delivery.delivered);
        }
        await until(() => sb.messages.length == 3);
        final sorted = sb.messages.toList()
          ..sort((x, y) => x.timestamp.compareTo(y.timestamp));
        expect(sorted.map((m) => m.timestamp), [100, 200, 300]);
      },
    );
    test(
      'connection failure preserves friendship; queued message delivers after authenticated reconnect',
      () async {
        await start();
        await approve();
        await a.close();
        await b.close();
        expect(sa.friends, contains(bob.id));
        expect(sb.friends, contains(alice.id));
        final message = ChatMessage(
          id: randomId(),
          peerId: bob.id,
          senderId: alice.id,
          text: 'after disconnect',
          timestamp: 100,
        );
        sa.messages.add(message);
        (la, lb) = MemoryLink.pair();
        a = PeerSession(la, alice, sa, expectedIdentity: bob.id);
        b = PeerSession(lb, bob, sb, expectedIdentity: alice.id);
        await Future.wait([a.start(), b.start()]);
        await until(
          () =>
              a.stage == FriendStage.trusted &&
              message.delivery == Delivery.delivered,
        );
        expect(sb.messages.single.text, message.text);
      },
    );
    test(
      'modified TLS ciphertext is rejected before application delivery',
      () async {
        await start();
        await approve();
        la.transform = (p) {
          if (p[0] == 2) p[p.length - 1] ^= 1;
          return p;
        };
        await a.channel.send({
          'type': 'message',
          'id': randomId(),
          'text': 'tampered',
          'time': 100,
        });
        await until(() => b.stage == FriendStage.closed);
        expect(sb.messages, isEmpty);
      },
    );
    test('replayed TLS ciphertext fails record authentication', () async {
      await start();
      await approve();
      final before = la.captured.length;
      final message = ChatMessage(
        id: randomId(),
        peerId: bob.id,
        senderId: alice.id,
        text: 'once',
        timestamp: 100,
      );
      sa.messages.add(message);
      await a.sendMessage(message);
      await until(() => message.delivery == Delivery.delivered);
      final records = la.captured.skip(before).where((p) => p[0] == 2).toList();
      for (final record in records) {
        lb.input.add(Uint8List.fromList(record));
      }
      await until(() => b.stage == FriendStage.closed);
      expect(sb.messages.length, 1);
    });
  });
  test(
    'SIMULATION: advertised certificate without its private key fails mutual TLS',
    () async {
      final (la, lb) = MemoryLink.pair();
      lb.transform = (p) {
        if (p[0] != 1) return p;
        final hello =
            jsonDecode(utf8.decode(p.sublist(1))) as Map<String, dynamic>;
        hello['certificate'] = attacker.certificate;
        return Uint8List.fromList([1, ...utf8.encode(jsonEncode(hello))]);
      };
      final a = SecureChannel(la, alice), b = SecureChannel(lb, bob);
      final errors = <Object>[];
      final subA = a.records.listen((_) {}, onError: errors.add),
          subB = b.records.listen((_) {}, onError: errors.add);
      final results = await Future.wait([
        a.start().then((_) => false).catchError((_) => true),
        b.start().then((_) => false).catchError((_) => true),
      ]);
      expect(results.any((failed) => failed), isTrue);
      await a.close();
      await b.close();
      await subA.cancel();
      await subB.cancel();
    },
  );
  test(
    'actual TLS over SIMULATED radio: a valid attacker certificate cannot replace a pinned friend',
    () async {
      final (la, lb) = MemoryLink.pair();
      final store = MemoryChatStore();
      store.friends[bob.id] = Friend(bob.id, 'Bob', bob.certificate);
      final a = PeerSession(la, alice, store, expectedIdentity: bob.id);
      final b = PeerSession(lb, attacker, MemoryChatStore());
      final result = await Future.wait([
        a.start().then((_) => false).catchError((_) => true),
        b.start().then((_) => false).catchError((_) => true),
      ]);
      expect(result.first, true);
      expect(store.friends.keys, [bob.id]);
      expect(a.stage, FriendStage.closed);
      await a.close();
      await b.close();
    },
  );
  test(
    'actual TLS over SIMULATED fragmented BLE: encrypted delivery at MTU 20 after a lost fragment',
    () async {
      late ReliablePacketLink la, lb;
      var dropped = false;
      la = ReliablePacketLink(
        'a',
        true,
        20,
        (frame) async {
          if (!dropped &&
              frame[0] == 3 &&
              ByteData.sublistView(frame).getUint16(5) == 2) {
            dropped = true;
            return;
          }
          lb.receive(frame);
        },
        () async {},
        ackTimeout: const Duration(milliseconds: 100),
      );
      lb = ReliablePacketLink(
        'b',
        false,
        20,
        (frame) async {
          la.receive(frame);
        },
        () async {},
        ackTimeout: const Duration(milliseconds: 100),
      );
      final sa = MemoryChatStore(), sb = MemoryChatStore();
      final a = PeerSession(la, alice, sa), b = PeerSession(lb, bob, sb);
      try {
        await Future.wait([a.start(requestFriend: true), b.start()]);
        await until(() => b.stage == FriendStage.incoming);
        await b.accept();
        await until(() => a.stage == FriendStage.verifying);
        expect(a.code, b.code);
        await a.confirmCode(true);
        await b.confirmCode(true);
        await until(
          () =>
              a.stage == FriendStage.trusted && b.stage == FriendStage.trusted,
        );
        final message = ChatMessage(
          id: randomId(),
          peerId: bob.id,
          senderId: alice.id,
          text: 'fragmented encrypted hello',
          timestamp: 100,
        );
        sa.messages.add(message);
        await a.sendMessage(message);
        await until(() => message.delivery == Delivery.delivered);
        expect(sb.messages.single.text, message.text);
        expect(dropped, true);
      } finally {
        await a.close();
        await b.close();
      }
    },
  );
}
