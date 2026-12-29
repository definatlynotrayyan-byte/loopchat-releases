import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/mailbox_crypto.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/social.dart';
import 'package:loopchat/platform/mailbox_engine.dart';
import 'package:loopchat/platform/online_directory.dart';

class TestDirectory extends OnlineDirectory {
  final Map<String, List<Map<String, dynamic>>> rows;
  TestDirectory(DeviceIdentity identity, this.rows)
    : super(identity, 'wss://relay.example');
  @override
  Future<Map<String, dynamic>> call(
    String action,
    Map<String, dynamic> data,
  ) async {
    if (action == 'mail-send') {
      final list = rows.putIfAbsent(data['peer'], () => []);
      if (!list.any((r) => r['id'] == data['id'])) {
        list.add({
          'id': data['id'],
          'from': identity.id,
          'envelope': data['envelope'],
          if (data['kind'] == 'media') 'kind': 'media',
        });
      }
      return {'ok': true};
    }
    if (action == 'mail-fetch') {
      return {
        'mediaQueue': 1,
        'messages': (rows[identity.id] ?? [])
            .where(
              (row) => data['media'] == true
                  ? row['kind'] == 'media'
                  : row['kind'] != 'media',
            )
            .take(2)
            .toList(),
      };
    }
    if (action == 'mail-ack') {
      rows[identity.id]?.removeWhere(
        (r) => (data['ids'] as List).contains(r['id']),
      );
      return {'ok': true};
    }
    throw StateError('Unexpected operation');
  }
}

class FailingMailboxStore extends MemoryChatStore {
  bool fail = false;
  @override
  Future<void> save() async {
    if (fail) throw StateError('Simulated persistence failure');
  }
}

class FullPeerDirectory extends TestDirectory {
  final String fullPeer;
  FullPeerDirectory(super.identity, super.rows, this.fullPeer);
  @override
  Future<Map<String, dynamic>> call(String action, Map<String, dynamic> data) {
    if (action == 'mail-send' && data['peer'] == fullPeer) {
      throw OnlineServiceException(429, 'Synthetic recipient inbox full');
    }
    return super.call(action, data);
  }
}

class PausedMailboxDirectory extends TestDirectory {
  final started = Completer<void>(), resume = Completer<void>();
  PausedMailboxDirectory(super.identity, super.rows);
  @override
  Future<Map<String, dynamic>> call(
    String action,
    Map<String, dynamic> data,
  ) async {
    if (action == 'mail-fetch') {
      if (!started.isCompleted) started.complete();
      await resume.future;
    }
    return super.call(action, data);
  }
}

class PausedOutgoingDirectory extends TestDirectory {
  final started = Completer<void>(), resume = Completer<void>();
  final String pendingId;
  PausedOutgoingDirectory(super.identity, super.rows, this.pendingId);
  @override
  Future<Map<String, dynamic>> call(
    String action,
    Map<String, dynamic> data,
  ) async {
    if (action == 'mail-send' && data['id'] == pendingId) {
      if (!started.isCompleted) started.complete();
      await resume.future;
    }
    return super.call(action, data);
  }
}

class HeldPeerDirectory extends TestDirectory {
  final String heldPeer;
  final started = Completer<void>(), release = Completer<void>();
  HeldPeerDirectory(super.identity, super.rows, this.heldPeer);
  @override
  Future<Map<String, dynamic>> call(
    String action,
    Map<String, dynamic> data,
  ) async {
    if (action == 'mail-send' &&
        data['peer'] == heldPeer &&
        !release.isCompleted) {
      if (!started.isCompleted) started.complete();
      await release.future;
    }
    return super.call(action, data);
  }
}

void main() {
  late DeviceIdentity a, b, attacker;
  setUpAll(() {
    a = DeviceIdentity.generate();
    b = DeviceIdentity.generate();
    attacker = DeviceIdentity.generate();
  });
  test(
    'A recipient rejection arriving before the server response cannot regress to Sent',
    () async {
      final rows = <String, List<Map<String, dynamic>>>{},
          store = MemoryChatStore(),
          id = randomId();
      store.friends[a.id] = Friend(a.id, 'Alice', a.certificate)
        ..supportsMailbox = true;
      final message = ChatMessage(
        id: id,
        peerId: a.id,
        senderId: b.id,
        text: 'Early receipt',
        timestamp: 100,
      );
      store.messages.add(message);
      final directory = PausedOutgoingDirectory(b, rows, id);
      final engine = MailboxEngine(
        store,
        b,
        directory,
        received: (_) {},
        changed: () {},
        live: (_) => false,
      );
      final sending = engine.sendPending();
      await directory.started.future;
      try {
        final receiptId = randomId();
        expect(
          await engine.receivePushed({
            'id': receiptId,
            'from': a.id,
            'receivedAt': 201,
            'sequence': 1,
            'envelope': await MailboxCrypto.seal(a, b.certificate, {
              'id': receiptId,
              'type': 'receipt',
              'message': id,
              'status': 'rejected',
            }),
          }),
          isTrue,
        );
        expect(message.delivery, Delivery.declined);
        directory.resume.complete();
        await sending;
        expect(message.delivery, Delivery.declined);
      } finally {
        if (!directory.resume.isCompleted) directory.resume.complete();
        await sending;
        await engine.close();
        directory.close();
      }
    },
  );
  test(
    'REAL encryption: a held peer upload cannot delay another recipient or duplicate queued messages',
    () async {
      final store = MemoryChatStore(),
          rows = <String, List<Map<String, dynamic>>>{};
      for (final p in [a, attacker]) {
        store.friends[p.id] = Friend(p.id, 'Synthetic peer', p.certificate)
          ..supportsMailbox = true;
      }
      ChatMessage outgoing(String peer, String text) => ChatMessage(
        id: randomId(),
        peerId: peer,
        senderId: b.id,
        text: text,
        timestamp: 100,
      );
      final first = outgoing(a.id, 'First for held peer'),
          second = outgoing(a.id, 'Second for held peer'),
          fast = outgoing(attacker.id, 'Independent destination');
      store.messages.addAll([first, second, fast]);
      final directory = HeldPeerDirectory(b, rows, a.id),
          accepted = Completer<void>(),
          laterAccepted = Completer<void>();
      ChatMessage? later;
      final engine = MailboxEngine(
        store,
        b,
        directory,
        received: (_) {},
        live: (_) => false,
        changed: () {
          if (fast.mailboxUploaded && !accepted.isCompleted) {
            accepted.complete();
          }
          if (later?.mailboxUploaded == true && !laterAccepted.isCompleted) {
            laterAccepted.complete();
          }
        },
      );
      final sending = engine.sendPending();
      try {
        await directory.started.future.timeout(const Duration(seconds: 5));
        await accepted.future.timeout(const Duration(seconds: 5));
        expect(first.delivery, Delivery.pending);
        expect(first.mailboxSubmitting, true);
        expect(second.mailboxUploaded, false);
        expect(fast.delivery, Delivery.sent);
        later = outgoing(
          attacker.id,
          'New text while the other peer is still held',
        );
        store.messages.add(later);
        final replay = engine.sendPending();
        await laterAccepted.future.timeout(const Duration(seconds: 5));
        expect(first.mailboxUploaded, false);
        directory.release.complete();
        await Future.wait([sending, replay]);
        expect(rows[a.id]!.map((r) => r['id']), [first.id, second.id]);
        expect(rows[attacker.id]!.map((r) => r['id']), [fast.id, later.id]);
        expect(
          (await MailboxCrypto.open(
            attacker,
            b.certificate,
            rows[attacker.id]!.first['envelope'],
          ))['text'],
          fast.text,
        );
      } finally {
        if (!directory.release.isCompleted) directory.release.complete();
        await sending;
        await engine.close();
        directory.close();
      }
    },
  );
  test(
    'New text bypasses a held inbox refresh without duplicate uploads',
    () async {
      final rows = <String, List<Map<String, dynamic>>>{},
          store = MemoryChatStore();
      store.friends[a.id] = Friend(a.id, 'Alice', a.certificate)
        ..supportsMailbox = true;
      final directory = PausedMailboxDirectory(b, rows);
      final engine = MailboxEngine(
        store,
        b,
        directory,
        received: (_) {},
        changed: () {},
        live: (_) => false,
      );
      final syncing = engine.sync();
      await directory.started.future;
      final id = randomId();
      store.messages.add(
        ChatMessage(
          id: id,
          peerId: a.id,
          senderId: b.id,
          text: 'Bypass slow refresh',
          timestamp: 100,
        ),
      );
      try {
        await Future.wait([
          engine.sendPending(),
          engine.sendPending(),
        ]).timeout(const Duration(seconds: 2));
        expect(directory.resume.isCompleted, isFalse);
        expect(rows[a.id]!.map((row) => row['id']), [id]);
        expect(store.messages.single.mailboxUploaded, isTrue);
      } finally {
        directory.resume.complete();
        await syncing;
        await engine.close();
        directory.close();
      }
    },
  );
  test(
    'Encrypted pushes persist without a fetch; duplicate routes create one message and one queued receipt',
    () async {
      final rows = <String, List<Map<String, dynamic>>>{},
          store = MemoryChatStore();
      store.friends[a.id] = Friend(a.id, 'Alice', a.certificate)
        ..supportsMailbox = true;
      final directory = TestDirectory(b, rows);
      var alerts = 0;
      final engine = MailboxEngine(
        store,
        b,
        directory,
        received: (_) => alerts++,
        changed: () {},
        live: (_) => false,
      );
      final id = randomId(),
          row = <String, dynamic>{
            'id': id,
            'from': a.id,
            'receivedAt': 200,
            'sequence': 1,
            'envelope': await MailboxCrypto.seal(a, b.certificate, {
              'id': id,
              'type': 'message',
              'text': 'Direct encrypted arrival',
              'time': 100,
            }),
          };
      try {
        expect(await engine.receivePushed(row), isTrue);
        expect(await engine.receivePushed(row), isTrue);
        expect(alerts, 1);
        expect(store.messages.length, 1);
        expect(store.messages.single.timestamp, 100);
        expect(store.social.mailboxReplies.length, 1);
        expect(
          store.social.mailboxReplies.values.single['status'],
          'delivered',
        );
        expect(
          rows,
          isEmpty,
          reason:
              'No network request is needed to display a valid pushed packet',
        );
        rows[b.id] = [row];
        await engine.sync();
        expect(alerts, 1);
        expect(rows[b.id], isEmpty);
        expect(
          await engine.receivePushed({...row, 'from': attacker.id}),
          isFalse,
        );
      } finally {
        await engine.close();
        directory.close();
      }
    },
  );
  test(
    'A held outgoing HTTP send cannot delay an authenticated incoming push',
    () async {
      final rows = <String, List<Map<String, dynamic>>>{},
          store = MemoryChatStore(),
          outgoing = randomId();
      store.friends[a.id] = Friend(a.id, 'Alice', a.certificate)
        ..supportsMailbox = true;
      store.messages.add(
        ChatMessage(
          id: outgoing,
          peerId: a.id,
          senderId: b.id,
          text: 'Held outbound request',
          timestamp: 100,
        ),
      );
      final directory = PausedOutgoingDirectory(b, rows, outgoing);
      var alerts = 0;
      final engine = MailboxEngine(
        store,
        b,
        directory,
        received: (_) => alerts++,
        changed: () {},
        live: (_) => false,
      );
      final syncing = engine.sync();
      await directory.started.future;
      final id = randomId(),
          row = <String, dynamic>{
            'id': id,
            'from': a.id,
            'receivedAt': 201,
            'sequence': 2,
            'envelope': await MailboxCrypto.seal(a, b.certificate, {
              'id': id,
              'type': 'message',
              'text': 'Incoming bypasses held send',
              'time': 101,
            }),
          };
      try {
        expect(
          await engine.receivePushed(row).timeout(const Duration(seconds: 2)),
          isTrue,
        );
        expect(alerts, 1);
        expect(directory.resume.isCompleted, isFalse);
        expect(store.messages.any((m) => m.id == id), isTrue);
        await engine.flushReceipts().timeout(const Duration(seconds: 2));
        expect(directory.resume.isCompleted, isFalse);
        final receipt = rows[a.id]!.single;
        final content = await MailboxCrypto.open(
          a,
          b.certificate,
          receipt['envelope'],
        );
        expect(content['message'], id);
        expect(content['status'], 'delivered');
        expect(store.social.mailboxReplies, isEmpty);
      } finally {
        directory.resume.complete();
        await syncing;
        await engine.close();
        directory.close();
      }
    },
  );
  test(
    'Failed pushed-message persistence never alerts, acknowledges or loses the retained packet',
    () async {
      final rows = <String, List<Map<String, dynamic>>>{},
          store = FailingMailboxStore();
      store.friends[a.id] = Friend(a.id, 'Alice', a.certificate)
        ..supportsMailbox = true;
      final directory = TestDirectory(b, rows);
      var alerts = 0;
      final engine = MailboxEngine(
        store,
        b,
        directory,
        received: (_) => alerts++,
        changed: () {},
        live: (_) => false,
      );
      final id = randomId(),
          row = <String, dynamic>{
            'id': id,
            'from': a.id,
            'receivedAt': 202,
            'sequence': 3,
            'envelope': await MailboxCrypto.seal(a, b.certificate, {
              'id': id,
              'type': 'message',
              'text': 'Retry after local disk failure',
              'time': 102,
            }),
          };
      rows[b.id] = [row];
      store.fail = true;
      try {
        await expectLater(engine.receivePushed(row), throwsStateError);
        expect(alerts, 0);
        expect(store.messages, isEmpty);
        expect(store.social.mailboxReplies, isEmpty);
        expect(rows[b.id], hasLength(1));
        store.fail = false;
        await engine.sync();
        expect(alerts, 1);
        expect(rows[b.id], isEmpty);
      } finally {
        store.fail = false;
        await engine.close();
        directory.close();
      }
    },
  );
  test(
    'REGRESSION: shutdown drains a pending inbox fetch before logout removes storage',
    () async {
      final id = randomId(), rows = <String, List<Map<String, dynamic>>>{};
      rows[b.id] = [
        {
          'id': id,
          'from': a.id,
          'envelope': await MailboxCrypto.seal(a, b.certificate, {
            'id': id,
            'type': 'message',
            'text': 'paused on network',
            'time': 100,
          }),
        },
      ];
      final store = MemoryChatStore();
      store.friends[a.id] = Friend(a.id, 'Alice', a.certificate)
        ..supportsMailbox = true;
      final directory = PausedMailboxDirectory(b, rows);
      var alerts = 0, closed = false;
      final engine = MailboxEngine(
        store,
        b,
        directory,
        received: (_) => alerts++,
        changed: () {},
        live: (_) => false,
      );
      final syncing = engine.sync();
      await directory.started.future;
      final closing = engine.close().then((_) => closed = true);
      await Future<void>.delayed(Duration.zero);
      expect(closed, false);
      directory.resume.complete();
      await syncing;
      await closing;
      expect(closed, true);
      expect(store.messages, isEmpty);
      expect(alerts, 0);
      expect(rows[b.id], hasLength(1));
    },
  );
  test(
    'REGRESSION: approved absent friends need no live capability handshake to queue, receive and acknowledge text',
    () async {
      final senderStore = MemoryChatStore(), receiverStore = MemoryChatStore();
      senderStore.friends[b.id] = Friend(b.id, 'Bob', b.certificate);
      receiverStore.friends[a.id] = Friend(a.id, 'Alice', a.certificate);
      final rows = <String, List<Map<String, dynamic>>>{};
      final message = ChatMessage(
        id: randomId(),
        peerId: b.id,
        senderId: a.id,
        text: 'You can read this after I close my app',
        timestamp: 100,
      );
      senderStore.messages.add(message);
      MailboxEngine sender() => MailboxEngine(
        senderStore,
        a,
        TestDirectory(a, rows),
        received: (_) {},
        changed: () {},
        live: (_) => false,
        eligible: (peer) => peer == b.id,
      );
      final first = sender();
      await first.sync();
      expect(message.delivery, Delivery.sent);
      expect(rows[b.id], hasLength(1));
      await first.close();
      final receiver = MailboxEngine(
        receiverStore,
        b,
        TestDirectory(b, rows),
        received: (_) {},
        changed: () {},
        live: (_) => false,
        eligible: (peer) => peer == a.id,
      );
      await receiver.sync();
      expect(receiverStore.messages.single.text, message.text);
      receiverStore.messages.single
        ..seenAt = 200
        ..readReceiptPending = true;
      await receiver.sync();
      await receiver.close();
      final returning = sender();
      await returning.sync();
      expect(message.delivery, Delivery.delivered);
      expect(message.seenAt, 200);
      await returning.close();
    },
  );
  test(
    'REGRESSION: one full recipient inbox cannot block incoming messages from other friends',
    () async {
      final id = randomId(), rows = <String, List<Map<String, dynamic>>>{};
      rows[b.id] = [
        {
          'id': id,
          'from': a.id,
          'envelope': await MailboxCrypto.seal(a, b.certificate, {
            'id': id,
            'type': 'message',
            'text': 'independent incoming',
            'time': 100,
          }),
        },
      ];
      final store = MemoryChatStore();
      for (final who in [a, attacker]) {
        store.friends[who.id] = Friend(
          who.id,
          'Synthetic friend',
          who.certificate,
        )..supportsMailbox = true;
      }
      final outgoing = ChatMessage(
        id: randomId(),
        peerId: attacker.id,
        senderId: b.id,
        text: 'retry when quota clears',
        timestamp: 101,
      );
      store.messages.add(outgoing);
      var alerts = 0;
      final engine = MailboxEngine(
        store,
        b,
        FullPeerDirectory(b, rows, attacker.id),
        received: (_) => alerts++,
        changed: () {},
        live: (_) => false,
      );
      await engine.sync();
      expect(outgoing.delivery, Delivery.pending);
      expect(store.messages.last.text, 'independent incoming');
      expect(alerts, 1);
      expect(rows[b.id], isEmpty);
      engine.close();
    },
  );
  test(
    'REAL JWE / SIMULATED storage: failed save remains retryable; disabled requests, malformed content and impersonation never display',
    () async {
      final rows = <String, List<Map<String, dynamic>>>{};
      final s = FailingMailboxStore()..fail = true;
      s.friends[a.id] = Friend(a.id, 'Alice', a.certificate)
        ..supportsMailbox = true;
      var alerts = 0;
      final engine = MailboxEngine(
        s,
        b,
        TestDirectory(b, rows),
        received: (_) => alerts++,
        changed: () {},
        live: (_) => false,
      );
      Future<void> enqueue(
        DeviceIdentity sender,
        Map<String, dynamic> payload,
      ) async {
        final id = randomId();
        rows.putIfAbsent(b.id, () => []).add({
          'id': id,
          'from': a.id,
          'envelope': await MailboxCrypto.seal(sender, b.certificate, {
            'id': id,
            ...payload,
          }),
        });
      }

      await enqueue(a, {
        'type': 'message',
        'text': 'save before ack',
        'time': 100,
      });
      await expectLater(engine.sync(), throwsStateError);
      expect(s.messages, isEmpty);
      expect(alerts, 0);
      expect(rows[b.id], hasLength(1));
      s.fail = false;
      await engine.sync();
      expect(s.messages, hasLength(1));
      expect(alerts, 1);
      expect(rows[b.id], isEmpty);
      expect(s.social.permissions[a.id], DmPermission.pending);
      s.social.allowMessageRequests = false;
      await enqueue(a, {
        'type': 'message',
        'text': 'requests disabled',
        'time': 101,
      });
      await engine.sync();
      expect(s.messages, hasLength(1));
      expect(alerts, 1);
      s.social.allowMessageRequests = true;
      await enqueue(attacker, {
        'type': 'message',
        'text': 'forged sender',
        'time': 102,
      });
      await enqueue(a, {'type': 'message', 'text': 'x' * 4097, 'time': 102});
      await engine.sync();
      expect(s.messages, hasLength(1));
      expect(alerts, 1);
      expect(rows[b.id], isEmpty);
      engine.close();
    },
  );
  test(
    'REAL JWE / SIMULATED three devices: group members receive independently; per-user Seen survives encoded vault state',
    () async {
      final rows = <String, List<Map<String, dynamic>>>{};
      final stores = {
        a.id: MemoryChatStore(),
        b.id: MemoryChatStore(),
        attacker.id: MemoryChatStore(),
      };
      for (final who in [a, b, attacker]) {
        for (final friend in [a, b, attacker].where((i) => i.id != who.id)) {
          stores[who.id]!.friends[friend.id] = Friend(
            friend.id,
            'Synthetic friend',
            friend.certificate,
          )..supportsMailbox = true;
        }
      }
      final group = ChatGroup(randomId(), a.id, 'Synthetic group', [
        a.id,
        b.id,
        attacker.id,
      ]);
      stores[a.id]!.groups[group.id] = group;
      final id = randomId();
      for (final peer in [b, attacker]) {
        stores[a.id]!.messages.add(
          ChatMessage(
            id: id,
            peerId: peer.id,
            senderId: a.id,
            text: 'no simultaneous attendance required',
            timestamp: 100,
            groupId: group.id,
          ),
        );
      }
      MailboxEngine engine(DeviceIdentity who) => MailboxEngine(
        stores[who.id]!,
        who,
        TestDirectory(who, rows),
        received: (_) {},
        changed: () {},
        live: (_) => false,
      );
      final sender = engine(a);
      await sender.sync();
      sender.close();
      final first = engine(b);
      await first.sync();
      await first.sync();
      expect(stores[b.id]!.groups[group.id]!.members, group.members);
      final resumedSender = engine(a);
      await resumedSender.sync();
      expect(stores[a.id]!.messages[0].delivery, Delivery.delivered);
      expect(stores[a.id]!.messages[1].delivery, Delivery.sent);
      stores[b.id]!.messages.single
        ..seenAt = 200
        ..readReceiptPending = true;
      await first.sync();
      first.close();
      await resumedSender.sync();
      expect(stores[a.id]!.messages[0].seenAt, 200);
      expect(stores[a.id]!.messages[1].seenAt, isNull);
      final later = engine(attacker);
      await later.sync();
      await later.sync();
      later.close();
      await resumedSender.sync();
      expect(
        stores[a.id]!.messages.every((m) => m.delivery == Delivery.delivered),
        true,
      );
      final encoded =
          jsonDecode(
                jsonEncode(
                  stores[a.id]!.messages.map((m) => m.toJson()).toList(),
                ),
              )
              as List;
      expect(ChatMessage.fromJson(encoded[0]).seenAt, 200);
      expect(ChatMessage.fromJson(encoded[1]).seenAt, isNull);
      resumedSender.close();
    },
  );
  test(
    'REAL JWE/JWS: pinned recipient/sender, randomized encryption and tamper rejection',
    () async {
      final payload = {
        'id': randomId(),
        'type': 'message',
        'text': 'private synthetic message',
      };
      final sealed = await MailboxCrypto.seal(a, b.certificate, payload);
      final second = await MailboxCrypto.seal(a, b.certificate, payload);
      expect(sealed, isNot(second));
      expect(sealed, isNot(contains(payload['text'])));
      expect(
        (await MailboxCrypto.open(b, a.certificate, sealed))['text'],
        payload['text'],
      );
      await expectLater(
        MailboxCrypto.open(attacker, a.certificate, sealed),
        throwsA(anything),
      );
      await expectLater(
        MailboxCrypto.open(b, attacker.certificate, sealed),
        throwsA(anything),
      );
      final pieces = sealed.split('.');
      pieces[3] = '${pieces[3][0] == 'A' ? 'B' : 'A'}${pieces[3].substring(1)}';
      await expectLater(
        MailboxCrypto.open(b, a.certificate, pieces.join('.')),
        throwsA(anything),
      );
      pieces[0] = base64Url
          .encode(
            utf8.encode(
              '{"alg":"RSA1_5","enc":"A256GCM","cty":"JWS","kid":"${b.id}"}',
            ),
          )
          .replaceAll('=', '');
      await expectLater(
        MailboxCrypto.open(b, a.certificate, pieces.join('.')),
        throwsFormatException,
      );
    },
  );
  test(
    'REAL JWE / SIMULATED storage: sender closes, receiver saves once, signed delivery and read receipts survive restart',
    () async {
      final rows = <String, List<Map<String, dynamic>>>{};
      final sa = MemoryChatStore(), sb = MemoryChatStore();
      sa.friends[b.id] = Friend(b.id, 'Bob', b.certificate)
        ..supportsMailbox = true;
      sb.friends[a.id] = Friend(a.id, 'Alice', a.certificate)
        ..supportsMailbox = true;
      var alerts = 0;
      MailboxEngine engine(MemoryChatStore s, DeviceIdentity i) =>
          MailboxEngine(
            s,
            i,
            TestDirectory(i, rows),
            received: (_) => alerts++,
            changed: () {},
            live: (_) => false,
          );
      final sender = engine(sa, a);
      final message = ChatMessage(
        id: randomId(),
        peerId: b.id,
        senderId: a.id,
        text: 'sender can leave',
        timestamp: 100,
      );
      sa.messages.add(message);
      await sender.sync();
      expect(message.delivery, Delivery.sent);
      expect(rows[b.id], hasLength(1));
      sender.close();
      final receiver = engine(sb, b);
      await receiver.sync();
      expect(sb.messages.single.text, message.text);
      expect(alerts, 1);
      expect(sb.messages.single.seenAt, isNull);
      final replay = {
        'id': message.id,
        'from': a.id,
        'envelope': message.mailboxEnvelope,
      };
      rows[b.id]!.add(replay);
      await receiver.sync();
      expect(alerts, 1);
      expect(sb.messages, hasLength(1));
      final restartedSender = engine(sa, a);
      await restartedSender.sync();
      expect(message.delivery, Delivery.delivered);
      expect(message.seenAt, isNull);
      final received = sb.messages.single;
      received.seenAt = 200;
      received.readReceiptPending = true;
      await receiver.sync();
      receiver.close();
      await restartedSender.sync();
      expect(message.seenAt, 200);
      expect(ChatMessage.fromJson(message.toJson()).seenAt, 200);
      expect(rows[b.id], isEmpty);
      expect(rows[a.id], isEmpty);
      restartedSender.close();
    },
  );
}
