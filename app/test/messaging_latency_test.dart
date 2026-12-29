import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/profile.dart';
import 'package:loopchat/core/session.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/transport.dart';
import 'support/memory_link.dart';
import 'directory_session_test.dart' show until;

void main() {
  late DeviceIdentity alice, bob;
  setUpAll(() {
    alice = DeviceIdentity.generate();
    bob = DeviceIdentity.generate();
  });

  test(
    'REGRESSION: slow encrypted persistence does not expire a live peer',
    () async {
      final (la, lb) = MemoryLink.pair();
      final sa = MemoryChatStore(), sb = PausedStore();
      final a = PeerSession(
        la,
        alice,
        sa,
        expectedIdentity: bob.id,
        directoryApproved: true,
      );
      final b = PeerSession(
        lb,
        bob,
        sb,
        expectedIdentity: alice.id,
        directoryApproved: true,
      );
      addTearDown(() async {
        sb.resume();
        await a.close();
        await b.close();
      });
      await Future.wait([a.start(requestFriend: true), b.start()]);
      await until(
        () => a.stage == FriendStage.trusted && b.stage == FriendStage.trusted,
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      sb.pause = Completer<void>();
      final message = ChatMessage(
        id: randomId(),
        peerId: bob.id,
        senderId: alice.id,
        text: 'durable write delayed',
        timestamp: 1,
      );
      sa.messages.add(message);
      await a.sendMessage(message);
      await Future<void>.delayed(const Duration(seconds: 22));
      expect(a.stage, FriendStage.trusted);
      expect(b.stage, FriendStage.trusted);
      expect(message.delivery, isNot(Delivery.delivered));
      sb.resume();
      await until(() => message.delivery == Delivery.delivered);
      expect(sb.messages.where((m) => m.id == message.id).length, 1);
    },
    timeout: const Timeout(Duration(seconds: 40)),
  );

  test(
    'REGRESSION: stalled persistence releases the carrier before waiting on disk',
    () async {
      final (la, lb) = MemoryLink.pair();
      final sa = PausedStore(), sb = MemoryChatStore();
      final a = PeerSession(
        la,
        alice,
        sa,
        expectedIdentity: bob.id,
        directoryApproved: true,
      );
      final b = PeerSession(
        lb,
        bob,
        sb,
        expectedIdentity: alice.id,
        directoryApproved: true,
      );
      addTearDown(() async {
        sa.resume();
        await a.close();
        await b.close();
      });
      await Future.wait([a.start(requestFriend: true), b.start()]);
      await until(
        () => a.stage == FriendStage.trusted && b.stage == FriendStage.trusted,
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      sa.pause = Completer<void>();
      final closing = a.close();
      await until(() => la.closed);
      expect(a.stage, FriendStage.closed);
      sa.resume();
      await closing;
    },
  );

  test(
    'Clock-skew migration preserves insertion order and group copies across restart',
    () {
      ChatMessage message(String id, int time, String peer) => ChatMessage(
        id: id,
        peerId: peer,
        senderId: alice.id,
        text: id,
        timestamp: time,
      );
      final rows = [
        message('first', 200000, bob.id),
        message('reply', 1000, bob.id),
        message('reply', 1000, 'another-peer'),
        message('last', 500, bob.id),
      ];
      expect(normalizeTimeline(rows), 3);
      expect(rows.map((m) => m.timelineOrder), [1, 2, 2, 3]);
      final restored = rows
          .map((m) => ChatMessage.fromJson(jsonDecode(jsonEncode(m.toJson()))))
          .toList();
      normalizeTimeline(restored);
      expect(restored.map((m) => m.timelineOrder), [1, 2, 2, 3]);
      expect(restored.map((m) => m.timestamp), [200000, 1000, 1000, 500]);
    },
  );

  test(
    'REAL TLS / SIMULATED relay: text and receipt pass throttled media; duplicate sends emit one alert',
    () async {
      final (la, lb) = MemoryLink.pair();
      final sa = MemoryChatStore(), sb = MemoryChatStore();
      final a = PeerSession(
        RelayMemoryLink(la),
        alice,
        sa,
        expectedIdentity: bob.id,
        directoryApproved: true,
      );
      final b = PeerSession(
        RelayMemoryLink(lb),
        bob,
        sb,
        expectedIdentity: alice.id,
        directoryApproved: true,
      );
      final incoming = <ChatMessage>[];
      final sub = b.receivedMessages.listen(incoming.add);
      addTearDown(() async {
        await sub.cancel();
        await a.close();
        await b.close();
      });
      await Future.wait([a.start(requestFriend: true), b.start()]);
      await until(
        () => a.stage == FriendStage.trusted && b.stage == FriendStage.trusted,
      );
      // A valid GIF header plus synthetic bytes exercises transport throttling,
      // not an image decoder or physical-radio benchmark.
      final bytes = [
        ...base64Decode(
          'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
        ),
        ...List.filled(600000, 0),
      ];
      final media = ChatMessage(
        id: randomId(),
        peerId: bob.id,
        senderId: alice.id,
        text: 'media',
        timestamp: 200000,
        media: MediaAsset('synthetic.gif', bytes),
      );
      sa.messages.add(media);
      final transfer = a.sendMessage(media);
      await Future<void>.delayed(const Duration(milliseconds: 350));
      // ignore: avoid_print
      print(
        'Starting text: ${a.stage.name}/${b.stage.name}; ${a.lastError}/${b.lastError}',
      );
      final text = ChatMessage(
        id: randomId(),
        peerId: bob.id,
        senderId: alice.id,
        text: 'reply while media waits',
        timestamp: 1000,
      );
      sa.messages.add(text);
      final clock = Stopwatch()..start();
      await a.sendMessage(text).timeout(const Duration(seconds: 3));
      await until(() => text.delivery == Delivery.delivered);
      // ignore: avoid_print
      print(
        'Simulated relay text receipt: ${clock.elapsedMilliseconds} ms; media ${media.delivery.name}',
      );
      expect(
        clock.elapsedMilliseconds,
        lessThan(1500),
        reason: 'Text must not wait for the four-second media throttle',
      );
      expect(media.delivery, isNot(Delivery.delivered));
      await a.sendMessage(text);
      expect(incoming.where((m) => m.id == text.id).length, 1);
      await transfer.timeout(const Duration(seconds: 15));
      // ignore: avoid_print
      print(
        'Simulated media transfer complete; stages ${a.stage.name}/${b.stage.name}, errors ${a.lastError}/${b.lastError}',
      );
      await until(() => media.delivery == Delivery.delivered);
      expect(sb.messages.map((m) => m.text), [
        'reply while media waits',
        'media',
      ]);
      expect(sb.messages.map((m) => m.timelineOrder), [1, 2]);
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test(
    'REAL TLS / SIMULATED transport: group icon updates and removal are authenticated and durable',
    () async {
      final (la, lb) = MemoryLink.pair();
      final sa = MemoryChatStore(), sb = MemoryChatStore();
      final a = PeerSession(
            la,
            alice,
            sa,
            expectedIdentity: bob.id,
            directoryApproved: true,
          ),
          b = PeerSession(
            lb,
            bob,
            sb,
            expectedIdentity: alice.id,
            directoryApproved: true,
          );
      addTearDown(() async {
        await a.close();
        await b.close();
      });
      await Future.wait([a.start(requestFriend: true), b.start()]);
      await until(
        () => a.stage == FriendStage.trusted && b.stage == FriendStage.trusted,
      );
      final icon = MediaAsset(
        'icon.gif',
        base64Decode(
          'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
        ),
      );
      final group = ChatGroup(randomId(), alice.id, 'Friends', [
        alice.id,
        bob.id,
      ], icon: icon);
      sa.groups[group.id] = group;
      await a.sendGroup(group);
      await until(() => sb.groups[group.id]?.icon?.id == icon.id);
      expect(
        ChatGroup.fromJson(sb.groups[group.id]!.toJson()).icon!.bytes,
        icon.bytes,
      );
      group.icon = null;
      await a.sendGroup(group);
      await until(() => sb.groups[group.id]?.icon == null);
      await expectLater(b.sendGroup(group), throwsStateError);
    },
  );
}

class PausedStore extends MemoryChatStore {
  Completer<void>? pause;
  void resume() {
    if (pause != null && !pause!.isCompleted) pause!.complete();
    pause = null;
  }

  @override
  Future<void> save() async {
    await pause?.future;
  }
}

class RelayMemoryLink implements PacketLink {
  final MemoryLink link;
  RelayMemoryLink(this.link);
  @override
  String get id => 'relay:${link.id}';
  @override
  bool get initiator => link.initiator;
  @override
  Stream<Uint8List> get packets => link.packets;
  @override
  Future<void> send(Uint8List packet) => link.send(packet);
  @override
  Future<void> close() => link.close();
}
