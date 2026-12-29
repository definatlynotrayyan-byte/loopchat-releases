import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:cryptography/cryptography.dart';
import 'package:loopchat/core/account.dart';
import 'package:loopchat/platform/vault.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/session.dart';
import 'package:loopchat/core/social.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/chat_controls.dart';
import 'package:loopchat/core/mailbox_crypto.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/platform/mailbox_engine.dart';
import 'mailbox_test.dart' show TestDirectory;
import 'package:loopchat/ui/emoji_picker.dart';
import 'support/memory_link.dart';
import 'support/v015_session.dart' as legacy;

Future<void> untilV020(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 8));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('V0.2.0 condition did not become true');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'REAL TLS / SIMULATED link: preserved V0.0.15 protocol still accepts V0.2.0 introduction and exchanges text',
    () async {
      final alice = DeviceIdentity.generate(), bob = DeviceIdentity.generate();
      final aStore = MemoryChatStore(), bStore = MemoryChatStore();
      aStore.friends[bob.id] = Friend(bob.id, 'Bob', bob.certificate);
      bStore.friends[alice.id] = Friend(alice.id, 'Alice', alice.certificate);
      final (aLink, bLink) = MemoryLink.pair();
      final a = PeerSession(aLink, alice, aStore);
      final b = legacy.PeerSession(bLink, bob, bStore);
      addTearDown(() async {
        await a.close();
        await b.close();
      });
      await Future.wait([a.start(), b.start()]);
      await untilV020(
        () =>
            a.stage == FriendStage.trusted &&
            b.stage == legacy.FriendStage.trusted,
      );
      expect(a.supportsChatControls, false);
      expect(a.supportsProfileStatus, false);
      final message = ChatMessage(
        id: randomId(),
        peerId: bob.id,
        senderId: alice.id,
        text: 'Text still works during a gradual update',
        timestamp: 100,
      );
      aStore.messages.add(message);
      await a.sendMessage(message);
      await untilV020(() => message.delivery == Delivery.delivered);
      expect(bStore.messages.single.text, message.text);
      expect(b.stage, legacy.FriendStage.trusted);
    },
  );

  test(
    'ACTUAL AES-GCM migration preserves the exact encrypted V0.0.15 backup and current identity',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'loopchat-v020-migration-',
      );
      final identity = DeviceIdentity.generate();
      final credentials = AccountCredentials(identity, randomBytes(32));
      final cipher = AesGcm.with256bits();
      try {
        final vault = await EncryptedVault.openAccount(
          credentials,
          supportDirectory: directory,
        );
        vault.profileName = 'Legacy account';
        await vault.save();
        final file = File(vault.storagePath);
        final original = await file.readAsBytes();
        final plain = await cipher.decrypt(
          SecretBox.fromConcatenation(original, nonceLength: 12, macLength: 16),
          secretKey: SecretKey(credentials.storageKey),
          aad: utf8.encode('LoopChat vault v3'),
        );
        final oldData = jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
        oldData.remove('experienceVersion');
        final legacy = await cipher.encrypt(
          utf8.encode(jsonEncode(oldData)),
          secretKey: SecretKey(credentials.storageKey),
          aad: utf8.encode('LoopChat vault v3'),
        );
        final legacyBytes = legacy.concatenation();
        await file.writeAsBytes(legacyBytes, flush: true);
        final upgraded = await EncryptedVault.openAccount(
          credentials,
          supportDirectory: directory,
        );
        expect(upgraded.profileName, 'Legacy account');
        expect(upgraded.identity.id, identity.id);
        final backup = File('${file.path}.pre-v020-backup');
        expect(await backup.readAsBytes(), legacyBytes);
        upgraded.social.drafts['conversation'] = 'saved after upgrade';
        await upgraded.save();
        final restarted = await EncryptedVault.openAccount(
          credentials,
          supportDirectory: directory,
        );
        expect(restarted.social.drafts['conversation'], 'saved after upgrade');
        expect(await backup.readAsBytes(), legacyBytes);
        await restarted.eraseLocalData(eraseLegacyKeys: false);
        expect(await backup.exists(), false);
      } finally {
        final resolved = directory.absolute.path;
        final temporaryRoot = Directory.systemTemp.absolute.path;
        if (!resolved.startsWith('$temporaryRoot${Platform.pathSeparator}')) {
          throw StateError('Unsafe test cleanup path');
        }
        await directory.delete(recursive: true);
      }
    },
  );

  test('V0.2.0 vault migration preserves old records and defaults safely', () {
    final legacySocial = SocialState.fromJson({
      'requests': true,
      'permissions': <String, String>{},
    });
    expect(legacySocial.drafts, isEmpty);
    expect(legacySocial.recentEmojis, isEmpty);
    expect(legacySocial.emojiUsage, isEmpty);
    expect(legacySocial.notificationSounds, true);
    expect(legacySocial.doNotDisturb, false);
    expect(legacySocial.readReceipts, true);

    final legacyMessage = ChatMessage.fromJson({
      'id': 'A' * 24,
      'peer': 'b' * 64,
      'sender': 'a' * 64,
      'text': 'legacy message',
      'time': 123,
      'delivery': 'delivered',
      'group': null,
      'media': null,
    });
    expect(legacyMessage.receivedAt, 123);
    expect(legacyMessage.reactions, isEmpty);
    expect(legacyMessage.editedAt, isNull);
    expect(legacyMessage.deletedAt, isNull);
  });

  test(
    'SIMULATED authenticated actors: copied group control ID cannot suppress another member edit',
    () async {
      final alice = 'a' * 64, bob = 'b' * 64, local = 'c' * 64;
      final store = MemoryChatStore();
      store.friends[alice] = Friend(alice, 'Alice', 'test certificate');
      store.friends[bob] = Friend(bob, 'Bob', 'test certificate');
      final group = ChatGroup(randomId(), alice, 'Friends', [
        alice,
        bob,
        local,
      ]);
      store.groups[group.id] = group;
      final message = ChatMessage(
        id: randomId(),
        peerId: alice,
        senderId: alice,
        groupId: group.id,
        text: 'original',
        timestamp: 100,
      );
      store.messages.add(message);
      final controls = ChatControls(store, local);
      final copiedId = randomId();
      await controls.receive(
        ChatMutation(
          id: copiedId,
          peerId: local,
          messageId: message.id,
          messageSenderId: alice,
          groupId: group.id,
          kind: MutationKind.reaction,
          timestamp: 200,
          emoji: '👍',
          active: true,
        ),
        bob,
      );
      await controls.receive(
        ChatMutation(
          id: copiedId,
          peerId: local,
          messageId: message.id,
          messageSenderId: alice,
          groupId: group.id,
          kind: MutationKind.edit,
          timestamp: 201,
          text: 'Alice edit',
        ),
        alice,
      );
      expect(message.text, 'Alice edit');
      expect(store.social.appliedMutationIds, hasLength(2));
      expect(
        SocialState.fromJson(store.social.toJson()).appliedMutationIds,
        hasLength(2),
      );
    },
  );

  test(
    'V0.2.0 state validates drafts, emoji frequency and mutation author',
    () {
      final identity = 'a' * 64;
      final state = SocialState();
      state.drafts['chat'] = 'encrypted draft';
      state.recentEmojis.add('🔥');
      state.emojiUsage['🔥'] = 4;
      state.pendingMutations.add(
        ChatMutation(
          id: 'M' * 24,
          peerId: identity,
          messageId: 'N' * 24,
          messageSenderId: identity,
          kind: MutationKind.reaction,
          timestamp: 100,
          emoji: '🔥',
          active: true,
          authorId: identity,
        ),
      );
      final restored = SocialState.fromJson(state.toJson());
      expect(restored.drafts['chat'], 'encrypted draft');
      expect(restored.emojiUsage['🔥'], 4);
      expect(restored.pendingMutations.single.authorId, identity);
      expect(
        () => SocialState.fromJson({
          'emojiUsage': {'🔥': -1},
        }),
        throwsFormatException,
      );
    },
  );

  testWidgets('V0.2.0 emoji picker supports categories, recent and selection', (
    tester,
  ) async {
    String? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => FilledButton(
            onPressed: () async {
              selected = await showDialog<String>(
                context: context,
                builder: (_) =>
                    const LoopEmojiPicker(recent: ['🔥'], usage: {'🔥': 8}),
              );
            },
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Recent'), findsOneWidget);
    await tester.tap(find.byTooltip('Recent'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('🔥'));
    await tester.pumpAndSettle();
    expect(selected, '🔥');
  });

  test(
    'REAL JWE / SIMULATED inbox: edit reaches an absent friend and receives a durable control acknowledgement',
    () async {
      final alice = DeviceIdentity.generate(), bob = DeviceIdentity.generate();
      final aStore = MemoryChatStore(), bStore = MemoryChatStore();
      aStore.friends[bob.id] = Friend(bob.id, 'Bob', bob.certificate)
        ..supportsMailbox = true
        ..supportsChatControls = true;
      bStore.friends[alice.id] = Friend(alice.id, 'Alice', alice.certificate)
        ..supportsMailbox = true
        ..supportsChatControls = true;
      final message = ChatMessage(
        id: randomId(),
        peerId: bob.id,
        senderId: alice.id,
        text: 'original',
        timestamp: 100,
      );
      aStore.messages.add(message);
      final edit = ChatMutation(
        id: randomId(),
        peerId: bob.id,
        messageId: message.id,
        messageSenderId: alice.id,
        kind: MutationKind.edit,
        timestamp: 200,
        text: 'edited offline',
      );
      aStore.social.pendingMutations.add(edit);
      final rows = <String, List<Map<String, dynamic>>>{};
      final a = MailboxEngine(
        aStore,
        alice,
        TestDirectory(alice, rows),
        received: (_) {},
        changed: () {},
        live: (_) => false,
      );
      final b = MailboxEngine(
        bStore,
        bob,
        TestDirectory(bob, rows),
        received: (_) {},
        changed: () {},
        live: (_) => false,
      );
      addTearDown(() async {
        await a.close();
        await b.close();
      });
      await a.sync();
      expect(edit.mailboxUploadedAt, isNotNull);
      expect(message.delivery, Delivery.sent);
      await b.sync();
      expect(bStore.messages.single.text, 'edited offline');
      await b.sync();
      await a.sync();
      expect(aStore.social.pendingMutations, isEmpty);
      expect(message.delivery, Delivery.delivered);
    },
  );

  test(
    'Controls reject cross-conversation targets and stale reaction events cannot undo a newer toggle',
    () async {
      final local = 'a' * 64, actor = 'b' * 64, other = 'c' * 64;
      final store = MemoryChatStore();
      store.friends[actor] = Friend(actor, 'Bob', 'test certificate');
      final message = ChatMessage(
        id: randomId(),
        peerId: actor,
        senderId: local,
        text: 'one conversation',
        timestamp: 1,
      );
      final privateOther = ChatMessage(
        id: message.id,
        peerId: other,
        senderId: local,
        text: 'another conversation',
        timestamp: 2,
      );
      store.messages.addAll([message, privateOther]);
      final controls = ChatControls(store, local);
      ChatMutation reaction(int time, bool active) => ChatMutation(
        id: randomId(),
        peerId: local,
        messageId: message.id,
        messageSenderId: local,
        kind: MutationKind.reaction,
        timestamp: time,
        emoji: '🔥',
        active: active,
      );
      await controls.receive(reaction(200, true), actor);
      await controls.receive(reaction(300, false), actor);
      await controls.receive(reaction(100, true), actor);
      expect(message.reactions, isEmpty);
      expect(privateOther.reactions, isEmpty);
    },
  );

  test(
    'REAL JWE / SIMULATED inbox: an old owner snapshot cannot restore a removed group member',
    () async {
      final owner = DeviceIdentity.generate(),
          recipient = DeviceIdentity.generate();
      final removed = 'c' * 64, id = randomId();
      final store = MemoryChatStore();
      store.friends[owner.id] = Friend(owner.id, 'Owner', owner.certificate)
        ..supportsMailbox = true;
      final rows = <String, List<Map<String, dynamic>>>{};
      final engine = MailboxEngine(
        store,
        recipient,
        TestDirectory(recipient, rows),
        received: (_) {},
        changed: () {},
        live: (_) => false,
      );
      addTearDown(engine.close);
      Future<void> receive(List<String> members, String text) async {
        final messageId = randomId();
        rows.putIfAbsent(recipient.id, () => []).add({
          'id': messageId,
          'from': owner.id,
          'envelope': await MailboxCrypto.seal(owner, recipient.certificate, {
            'id': messageId,
            'type': 'message',
            'text': text,
            'time': 100,
            'group': id,
            'groupInfo': {
              'id': id,
              'owner': owner.id,
              'name': 'Crew',
              'members': members,
            },
          }),
        });
        await engine.sync();
      }

      await receive([owner.id, recipient.id, removed], 'before removal');
      await receive([owner.id, recipient.id], 'after removal');
      await receive([owner.id, recipient.id, removed], 'delayed old snapshot');
      expect(store.groups[id]!.members, [owner.id, recipient.id]);
      expect(store.messages, hasLength(3));
      final restored = SocialState.fromJson(store.social.toJson());
      expect(restored.removedGroupMembers[id], {removed});
    },
  );

  group('REAL TLS / SIMULATED transport: V0.2.0 controls', () {
    late DeviceIdentity alice, bob;
    late MemoryChatStore aliceStore, bobStore;
    late PeerSession aliceSession, bobSession;

    setUp(() async {
      alice = DeviceIdentity.generate();
      bob = DeviceIdentity.generate();
      aliceStore = MemoryChatStore()
        ..profileName = 'Alice'
        ..friends[bob.id] = Friend(bob.id, 'Bob', bob.certificate);
      bobStore = MemoryChatStore()
        ..profileName = 'Bob'
        ..friends[alice.id] = Friend(alice.id, 'Alice', alice.certificate);
      final (aliceLink, bobLink) = MemoryLink.pair();
      aliceSession = PeerSession(aliceLink, alice, aliceStore);
      bobSession = PeerSession(bobLink, bob, bobStore);
      await Future.wait([aliceSession.start(), bobSession.start()]);
      await untilV020(
        () =>
            aliceSession.stage == FriendStage.trusted &&
            bobSession.stage == FriendStage.trusted,
      );
      expect(aliceSession.supportsChatControls, true);
      expect(bobSession.supportsChatControls, true);
    });

    tearDown(() async {
      await aliceSession.close();
      await bobSession.close();
    });

    Future<ChatMessage> sendMessage({String text = 'original'}) async {
      final message = ChatMessage(
        id: randomId(),
        peerId: bob.id,
        senderId: alice.id,
        text: text,
        timestamp: DateTime.now().millisecondsSinceEpoch - 400000,
      );
      aliceStore.messages.add(message);
      await aliceSession.sendMessage(message);
      await untilV020(() => message.delivery == Delivery.delivered);
      return message;
    }

    Future<ChatMutation> control(
      ChatMessage message,
      MutationKind kind, {
      String? text,
      String? emoji,
      bool? active,
    }) async {
      final event = ChatMutation(
        id: randomId(),
        peerId: bob.id,
        messageId: message.id,
        messageSenderId: message.senderId,
        kind: kind,
        timestamp: DateTime.now().millisecondsSinceEpoch,
        text: text,
        emoji: emoji,
        active: active,
      );
      aliceStore.social.pendingMutations.add(event);
      await aliceSession.sendMutation(event);
      await untilV020(
        () => !aliceStore.social.pendingMutations.any((e) => e.id == event.id),
      );
      return event;
    }

    test(
      'edit, reaction, pin and delete synchronize with acknowledgements',
      () async {
        final message = await sendMessage();
        final remote = bobStore.messages.single;
        expect(remote.receivedAt, greaterThan(remote.timestamp));

        await control(message, MutationKind.edit, text: 'edited securely');
        await untilV020(() => remote.text == 'edited securely');
        expect(remote.editedAt, isNotNull);

        final reaction = await control(
          message,
          MutationKind.reaction,
          emoji: '🔥',
          active: true,
        );
        await untilV020(
          () => remote.reactions['🔥']?.contains(alice.id) == true,
        );
        await aliceSession.sendMutation(reaction);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(remote.reactions['🔥'], {
          alice.id,
        }, reason: 'Replay is idempotent');

        await control(message, MutationKind.pin, active: true);
        await untilV020(() => remote.pinnedBy == alice.id);

        await control(message, MutationKind.delete);
        await untilV020(() => remote.deletedAt != null);
        expect(remote.text, isEmpty);
        expect(remote.reactions, isEmpty);
        expect(remote.pinnedBy, isNull);
        expect(remote.originalText, isNull);
      },
    );

    test('control arriving before its message is durably deferred', () async {
      final future = ChatMessage(
        id: randomId(),
        peerId: bob.id,
        senderId: alice.id,
        text: 'old text',
        timestamp: 100,
      );
      final event = ChatMutation(
        id: randomId(),
        peerId: bob.id,
        messageId: future.id,
        messageSenderId: alice.id,
        kind: MutationKind.edit,
        timestamp: 200,
        text: 'new text',
      );
      aliceStore.social.pendingMutations.add(event);
      await aliceSession.sendMutation(event);
      await untilV020(() => bobStore.social.deferredMutations.isNotEmpty);
      aliceStore.messages.add(future);
      await aliceSession.sendMessage(future);
      await untilV020(() => bobStore.messages.any((m) => m.id == future.id));
      expect(
        bobStore.messages.singleWhere((m) => m.id == future.id).text,
        'new text',
      );
      expect(bobStore.social.deferredMutations, isEmpty);
    });

    test(
      'An original retry after editing retains one message without closing the session',
      () async {
        final message = await sendMessage();
        await control(message, MutationKind.edit, text: 'updated');
        await untilV020(() => bobStore.messages.single.text == 'updated');
        message.delivery = Delivery.retrying;
        await aliceSession.sendMessage(message);
        await untilV020(() => message.delivery == Delivery.delivered);
        expect(bobStore.messages, hasLength(1));
        expect(bobStore.messages.single.text, 'updated');
        expect(bobSession.stage, FriendStage.trusted);
      },
    );

    test(
      'group owner can revoke a removed member on the trusted channel',
      () async {
        final group = ChatGroup(randomId(), alice.id, 'Road crew', [
          alice.id,
          bob.id,
        ]);
        aliceStore.groups[group.id] = group;
        await aliceSession.sendGroup(group);
        await untilV020(() => bobStore.groups.containsKey(group.id));
        await aliceSession.sendGroupRevocation(group.id);
        await untilV020(() => !bobStore.groups.containsKey(group.id));
      },
    );

    test(
      'an old authenticated owner snapshot cannot restore removed members',
      () async {
        final third = 'c' * 64;
        final original = ChatGroup(randomId(), alice.id, 'Crew', [
          alice.id,
          bob.id,
          third,
        ]);
        aliceStore.groups[original.id] = original;
        await aliceSession.sendGroup(original);
        await untilV020(() => bobStore.groups.containsKey(original.id));
        final current = ChatGroup(original.id, alice.id, 'Crew', [
          alice.id,
          bob.id,
        ]);
        aliceStore.groups[original.id] = current;
        await aliceSession.sendGroup(current);
        await untilV020(
          () => !bobStore.groups[original.id]!.members.contains(third),
        );
        await aliceSession.sendGroup(original);
        // A subsequent acknowledged message proves the preceding snapshot was
        // processed by the serial authenticated channel.
        await sendMessage(text: 'barrier after delayed snapshot');
        expect(bobStore.groups[original.id]!.members, [alice.id, bob.id]);
        expect(bobStore.social.removedGroupMembers[original.id], {third});
        expect(bobSession.stage, FriendStage.trusted);
      },
    );

    test(
      'leaving is acknowledged, retryable and cannot be undone by an old invitation',
      () async {
        final third = 'c' * 64;
        final original = ChatGroup(randomId(), alice.id, 'Crew', [
          alice.id,
          bob.id,
          third,
        ]);
        aliceStore.groups[original.id] = original;
        await aliceSession.sendGroup(original);
        await untilV020(() => bobStore.groups.containsKey(original.id));
        final controller = LoopController(bobStore, bob)
          ..sessions.add(bobSession);
        addTearDown(controller.dispose);
        await controller.leaveGroup(original.id);
        expect(aliceStore.groups[original.id]!.members, [alice.id, third]);
        expect(bobStore.groups, isEmpty);
        expect(bobStore.social.revokedIncomingGroups, contains(original.id));
        await bobSession.sendGroupLeave(original.id);
        await aliceSession.channel.send({
          'type': 'group',
          'id': original.id,
          'name': original.name,
          'members': [alice.id, bob.id, third],
        });
        await sendMessage(text: 'barrier after stale invitation');
        expect(bobStore.groups, isEmpty);
        expect(aliceSession.stage, FriendStage.trusted);
        expect(bobSession.stage, FriendStage.trusted);
      },
    );

    test(
      'forged edit of another sender closes the authenticated session',
      () async {
        final message = await sendMessage(text: 'cannot be forged');
        await bobSession.channel.send({
          'type': 'mutation',
          'event': {
            'id': randomId(),
            'message': message.id,
            'sender': alice.id,
            'kind': 'edit',
            'time': DateTime.now().millisecondsSinceEpoch,
            'text': 'forged by Bob',
          },
        });
        await untilV020(() => aliceSession.stage == FriendStage.closed);
        expect(aliceStore.messages.single.text, 'cannot be forged');
      },
    );
  });
}
