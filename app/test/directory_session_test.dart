import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/session.dart';
import 'package:loopchat/core/social.dart';
import 'package:loopchat/core/store.dart';
import 'support/memory_link.dart';

Future<void> until(bool Function() condition) async {
  final end = DateTime.now().add(const Duration(seconds: 12));
  while (!condition()) {
    if (DateTime.now().isAfter(end)) {
      throw TimeoutException('Friend connection timed out');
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
    'REAL TLS / SIMULATED transport: directory-approved pins establish friendship and deliver without another prompt',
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
      expect(sa.social.permissions[bob.id], DmPermission.accepted);
      expect(sb.social.permissions[alice.id], DmPermission.accepted);
      final message = ChatMessage(
        id: randomId(),
        peerId: bob.id,
        senderId: alice.id,
        text: 'private username-path message',
        timestamp: 12345,
      );
      sa.messages.add(message);
      await a.sendMessage(message);
      await until(() => message.delivery == Delivery.delivered);
      expect(sb.messages.single.text, message.text);
      expect(
        utf8.decode(
          la.captured.expand((p) => p).toList(),
          allowMalformed: true,
        ),
        isNot(contains(message.text)),
      );
    },
  );
  test(
    'REAL TLS / SIMULATED transport: directory approval never accepts a different device identity',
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
          b = PeerSession(lb, attacker, sb);
      addTearDown(() async {
        await a.close();
        await b.close();
      });
      await Future.wait([
        a.start(requestFriend: true).catchError((Object _) {}),
        b.start().catchError((Object _) {}),
      ]);
      await until(() => a.stage == FriendStage.closed);
      expect(sa.friends, isEmpty);
      expect(sa.messages, isEmpty);
    },
  );
  test('Directory auto-approval requires an explicit identity pin', () {
    final (link, _) = MemoryLink.pair();
    expect(
      () =>
          PeerSession(link, alice, MemoryChatStore(), directoryApproved: true),
      throwsArgumentError,
    );
    link.close();
  });
}
