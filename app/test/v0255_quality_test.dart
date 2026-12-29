import 'dart:convert';
import 'dart:io';
import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/account.dart';
import 'package:loopchat/core/group_authority.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/mailbox_crypto.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/pending_deletions.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/usage_agreement.dart';
import 'package:loopchat/platform/group_directory.dart';
import 'package:loopchat/platform/online_directory.dart';
import 'package:flutter/material.dart';
import 'package:loopchat/ui/account_screen.dart';
import 'package:loopchat/platform/vault.dart';
import 'package:loopchat/platform/mailbox_engine.dart';
import 'package:loopchat/platform/ble_transport.dart';
import 'package:loopchat/core/social.dart';
import 'mailbox_test.dart' as fixtures;

class CountingStore extends MemoryChatStore {
  int writes = 0;
  @override
  Future<void> save() async {
    writes++;
  }
}

class FailingCloseRadio extends BleTransport {
  int closes = 0;
  @override
  Future<void> dispose() async {
    if (++closes == 1) throw StateError('Simulated native close failure');
  }
}

class HeldSaveStore extends MemoryChatStore {
  final started = Completer<void>(), release = Completer<void>();
  @override
  Future<void> save() async {
    if (!started.isCompleted) started.complete();
    await release.future;
  }
}

class HeldGroups extends OnlineDirectory {
  final started = Completer<void>(), release = Completer<void>();
  final events = <String>[];
  HeldGroups(DeviceIdentity identity) : super(identity, 'wss://relay.example');
  @override
  Future<String> register(String username) async => username;
  @override
  Future<List<OnlineFriendRequest>> sync() async => [];
  @override
  Future<Map<String, dynamic>> call(
    String action,
    Map<String, dynamic> data,
  ) async {
    events.add(action);
    if (action == 'mail-fetch') return {'messages': [], 'mediaQueue': 1};
    if (action == 'group-get') {
      if (!started.isCompleted) started.complete();
      await release.future;
      throw OnlineServiceException(403, 'Removed');
    }
    throw StateError('Unexpected test action $action');
  }
}

class BatchDirectory extends fixtures.TestDirectory {
  final acknowledgements = <List<String>>[];
  BatchDirectory(super.identity, super.rows);
  @override
  Future<Map<String, dynamic>> call(
    String action,
    Map<String, dynamic> data,
  ) async {
    if (action == 'mail-fetch') {
      return {
        'mediaQueue': 1,
        'messages': (rows[identity.id] ?? [])
            .where(
              (row) => data['media'] == true
                  ? row['kind'] == 'media'
                  : row['kind'] != 'media',
            )
            .take(data['batch'] as int? ?? 2)
            .toList(),
      };
    }
    if (action == 'mail-ack') {
      acknowledgements.add(List<String>.from(data['ids']));
    }
    return super.call(action, data);
  }
}

class Records implements AccountRecords {
  final data = <String, String>{};
  @override
  Future<String?> read(String key) async => data[key];
  @override
  Future<void> write(String key, String value) async {
    data[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    data.remove(key);
  }
}

class GroupService extends OnlineDirectory {
  Map<String, dynamic> snapshot, next;
  bool reject = false;
  GroupService(DeviceIdentity identity, this.snapshot, this.next)
    : super(identity, 'wss://relay.example');
  @override
  Future<Map<String, dynamic>> call(
    String action,
    Map<String, dynamic> data,
  ) async {
    if (action == 'group-get') return snapshot;
    if (action == 'group-change') {
      if (reject) throw OnlineServiceException(403, 'Not permitted');
      snapshot = next;
      return {'proof': next['proof']};
    }
    throw StateError('Unexpected test API $action');
  }
}

Future<Map<String, dynamic>> proof(
  DeviceIdentity identity,
  String action,
  Map<String, dynamic> data,
) async {
  final nonce = randomId(), payload = jsonEncode(data);
  return {
    'certificate': identity.certificate,
    'nonce': nonce,
    'payload': payload,
    'signature': await MailboxCrypto.signDirectoryRequest(
      identity,
      nonce,
      '/v2/directory/$action',
      payload,
    ),
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DeviceIdentity owner, admin, member;
  setUpAll(() {
    owner = DeviceIdentity.generate();
    admin = DeviceIdentity.generate();
    member = DeviceIdentity.generate();
  });
  test(
    'Logout shutdown drains an in-flight directory account save before releasing the vault',
    () async {
      final store = HeldSaveStore()
        ..agreementVersion = usageAgreementVersion
        ..agreementAcceptedAt = 1;
      final service = HeldGroups(owner),
          c = LoopController(store, owner, onlineService: service)
            ..accountUsername = 'logout_owner';
      final refresh = c.refreshOnlineFriends();
      await store.started.future;
      var stopped = false;
      final stopping = c.shutdown().then((_) => stopped = true);
      try {
        // Give native/network teardown time to finish. The account write is
        // deliberately held; a shutdown acknowledgement would be premature.
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(stopped, isFalse);
      } finally {
        store.release.complete();
        await refresh;
        await stopping;
        c.dispose();
      }
      expect(stopped, isTrue);
    },
  );
  test(
    'Logout retries a native cleanup failure without repeating completed teardown or losing account data',
    () async {
      final store = MemoryChatStore()
        ..profileName = 'Preserved encrypted account';
      final radio = FailingCloseRadio();
      final c = LoopController(store, owner, transport: radio);
      var closed = false;
      c.receivedMessages.listen((_) {}, onDone: () => closed = true);
      await expectLater(c.shutdown(), throwsStateError);
      expect(closed, false);
      await c.shutdown();
      expect(closed, true);
      expect(radio.closes, 2);
      await c.shutdown();
      expect(radio.closes, 2);
      expect(store.profileName, 'Preserved encrypted account');
      c.dispose();
    },
  );
  test(
    'Idle group refresh verifies without rewriting the encrypted account snapshot',
    () async {
      final store = CountingStore(),
          id = randomId(),
          members = [owner.id, admin.id];
      final signed = await proof(owner, 'group-set', {
        'id': id,
        'owner': owner.id,
        'revision': 1,
        'members': members,
        'admins': [],
      });
      store.groups[id] = ChatGroup(id, owner.id, 'Crew', members)
        ..authorityProof = signed
        ..authorityRevision = 1;
      store.friends[owner.id] = Friend(owner.id, 'Owner', owner.certificate);
      final snapshot = {
        'proof': signed,
        'certificates': {
          owner.id: owner.certificate,
          admin.id: admin.certificate,
        },
      };
      final service = GroupService(admin, snapshot, snapshot),
          directory = GroupDirectory(
            store,
            admin,
            GroupService(admin, snapshot, snapshot),
          );
      try {
        await directory.load(id, force: true);
        await directory.load(id, force: true);
        expect(store.writes, 0);
      } finally {
        service.close();
        directory.directory.close();
      }
    },
  );
  test(
    'Unrelated slow group metadata does not hold up private inbox synchronization',
    () async {
      final store = MemoryChatStore()
        ..agreementVersion = usageAgreementVersion
        ..agreementAcceptedAt = 1;
      final group = ChatGroup(randomId(), owner.id, 'Crew', [
        owner.id,
        admin.id,
      ]);
      store.groups[group.id] = group;
      store.friends[owner.id] = Friend(owner.id, 'Owner', owner.certificate);
      final service = HeldGroups(admin),
          c = LoopController(store, admin, onlineService: service)
            ..accountUsername = 'latency_admin';
      try {
        await c.refreshOnlineFriends().timeout(const Duration(seconds: 2));
        await service.started.future.timeout(const Duration(seconds: 2));
        expect(
          service.events.indexOf('mail-fetch'),
          lessThan(service.events.indexOf('group-get')),
        );
      } finally {
        service.release.complete();
        await c.shutdown();
        c.dispose();
      }
    },
  );
  test(
    'Eight encrypted catch-up messages are deduplicated and share one durable acknowledgement request',
    () async {
      final rows = <String, List<Map<String, dynamic>>>{},
          sender = MemoryChatStore(),
          recipient = MemoryChatStore();
      sender.friends[admin.id] = Friend(admin.id, 'Peer', admin.certificate)
        ..supportsMailbox = true;
      recipient.friends[owner.id] = Friend(owner.id, 'Owner', owner.certificate)
        ..supportsMailbox = true;
      recipient.social.permissions[owner.id] = DmPermission.accepted;
      for (var i = 0; i < 8; i++) {
        sender.messages.add(
          ChatMessage(
            id: randomId(),
            peerId: admin.id,
            senderId: owner.id,
            text: 'Message $i',
            timestamp: i + 1,
          ),
        );
      }
      final out = BatchDirectory(owner, rows),
          incoming = BatchDirectory(admin, rows);
      final a = MailboxEngine(
            sender,
            owner,
            out,
            received: (_) {},
            changed: () {},
            live: (_) => false,
          ),
          b = MailboxEngine(
            recipient,
            admin,
            incoming,
            received: (_) {},
            changed: () {},
            live: (_) => false,
          );
      try {
        await a.sync();
        await a.close();
        await b.sync();
        expect(recipient.messages.length, 8);
        expect(incoming.acknowledgements.map((ids) => ids.length).toList(), [
          8,
        ]);
        await b.sync();
        expect(recipient.messages.length, 8);
      } finally {
        await a.close();
        await b.close();
        out.close();
        incoming.close();
      }
    },
  );
  test(
    'Missing established account database never silently creates an empty replacement',
    () async {
      final folder = await Directory.systemTemp.createTemp(
        'loopchat-missing-vault-',
      );
      try {
        await expectLater(
          EncryptedVault.openAccount(
            AccountCredentials(owner, List.filled(32, 9)),
            supportDirectory: folder,
            requireExisting: true,
          ),
          throwsStateError,
        );
        expect(await folder.list().toList(), isEmpty);
      } finally {
        await folder.delete();
      }
    },
  );
  test(
    'A former owner cannot forge a higher checkpoint after transferring ownership; cached proofs still reject tampering',
    () async {
      final id = randomId(), members = [owner.id, admin.id, member.id];
      final root = await proof(owner, 'group-set', {
        'id': id,
        'owner': owner.id,
        'revision': 1,
        'members': members,
        'admins': [],
      });
      final transfer = await proof(owner, 'group-change', {
        'id': id,
        'revision': 2,
        'action': 'transfer',
        'member': admin.id,
      });
      final known = ChatGroup(id, admin.id, 'Crew', members)
        ..authorityRootOwner = owner.id
        ..authorityProof = {
          'root': root,
          'changes': [transfer],
        }
        ..authorityRevision = 2;
      final forged = await proof(owner, 'group-set', {
        'id': id,
        'owner': owner.id,
        'revision': 99,
        'members': members,
        'admins': [member.id],
      });
      expect(
        () => GroupAuthority.verify(forged, known, latest: true),
        throwsFormatException,
      );
      final checkpoint = await proof(admin, 'group-set', {
        'id': id,
        'owner': admin.id,
        'revision': 3,
        'members': members,
        'admins': [],
      });
      expect(
        GroupAuthority.verify(checkpoint, known, latest: true).owner,
        admin.id,
      );
      GroupAuthority.verify(root, owner.id);
      final tampered = {
        ...root,
        'payload': root['payload'].replaceAll('revision":1', 'revision":4'),
      };
      expect(
        () => GroupAuthority.verify(tampered, owner.id),
        throwsFormatException,
      );
    },
  );
  testWidgets(
    'Sign-up requires explicit agreement and prevents duplicate form submission',
    (tester) async {
      var creates = 0;
      await tester.pumpWidget(
        AccountScreen(
          onSubmit: (_, _) async {},
          onCreate: (_, _, _) async {
            creates++;
          },
        ),
      );
      await tester.enterText(
        find.byKey(const Key('accountUsername')),
        'new_person',
      );
      await tester.enterText(
        find.byKey(const Key('accountPassword')),
        'password12345',
      );
      final inputs = find.byType(TextField);
      await tester.enterText(inputs.last, 'password12345');
      await tester.ensureVisible(
        find.widgetWithText(FilledButton, 'Create account'),
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
      await tester.pump();
      expect(creates, 0);
      expect(
        find.text(
          'Read and accept the usage agreement before registering your handle.',
        ),
        findsOneWidget,
      );
      await tester.ensureVisible(find.byKey(const Key('signupAgreement')));
      await tester.tap(find.byKey(const Key('signupAgreement')));
      await tester.pump();
      await tester.ensureVisible(
        find.widgetWithText(FilledButton, 'Create account'),
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
      await tester.pump();
      expect(creates, 1);
    },
  );
  test(
    'REAL signatures: admin removal and ownership transfer form a verifiable chain; forged role escalations fail',
    () async {
      final id = randomId(), members = [owner.id, admin.id, member.id];
      final root = await proof(owner, 'group-set', {
        'id': id,
        'owner': owner.id,
        'revision': 1,
        'members': members,
        'admins': [admin.id],
      });
      final remove = await proof(admin, 'group-change', {
        'id': id,
        'revision': 2,
        'action': 'remove',
        'member': member.id,
      });
      final transfer = await proof(owner, 'group-change', {
        'id': id,
        'revision': 3,
        'action': 'transfer',
        'member': admin.id,
      });
      final authority = GroupAuthority.verify({
        'root': root,
        'changes': [remove, transfer],
      }, owner.id);
      expect(authority.owner, admin.id);
      expect(authority.members, [owner.id, admin.id]);
      expect(authority.revision, 3);
      final forged = await proof(member, 'group-change', {
        'id': id,
        'revision': 2,
        'action': 'promote',
        'member': member.id,
      });
      expect(
        () => GroupAuthority.verify({
          'root': root,
          'changes': [forged],
        }, owner.id),
        throwsFormatException,
      );
      expect(
        () => GroupAuthority.verify({
          'root': root,
          'changes': [transfer],
        }, owner.id),
        throwsFormatException,
      );
      expect(
        () => GroupAuthority.verify({
          'root': root,
          'changes': [remove, transfer],
        }, member.id),
        throwsFormatException,
      );
    },
  );
  test(
    'REAL proofs / SIMULATED backend: denied group action preserves roster; accepted admin removal persists authority',
    () async {
      final id = randomId(),
          members = [owner.id, admin.id, member.id],
          store = MemoryChatStore();
      final root = await proof(owner, 'group-set', {
        'id': id,
        'owner': owner.id,
        'revision': 1,
        'members': members,
        'admins': [admin.id],
      });
      final removal = await proof(admin, 'group-change', {
        'id': id,
        'revision': 2,
        'action': 'ban',
        'member': member.id,
      });
      final certs = {
        for (final person in [owner, admin, member])
          person.id: person.certificate,
      };
      final service = GroupService(
        admin,
        {'proof': root, 'certificates': certs},
        {
          'proof': {
            'root': root,
            'changes': [removal],
          },
          'certificates': certs,
          'banned': [member.id],
        },
      );
      store.groups[id] = ChatGroup(id, owner.id, 'Crew', members.toList())
        ..authorityProof = root
        ..authorityRevision = 1;
      for (final person in [owner, member]) {
        store.friends[person.id] = Friend(
          person.id,
          'Member',
          person.certificate,
        );
      }
      final directory = GroupDirectory(store, admin, service);
      try {
        service.reject = true;
        await expectLater(
          directory.change(id, 'ban', member: member.id),
          throwsA(isA<OnlineServiceException>()),
        );
        expect(store.groups[id]!.members, members);
        service.reject = false;
        await directory.change(id, 'ban', member: member.id);
        final restored = ChatGroup.fromJson(
          jsonDecode(jsonEncode(store.groups[id]!.toJson())),
        );
        expect(restored.members, [owner.id, admin.id]);
        expect(restored.banned, {member.id});
        expect(
          GroupAuthority.verify(
            restored.authorityProof,
            restored.authorityRootOwner!,
          ).revision,
          2,
        );
      } finally {
        service.close();
      }
    },
  );
  test(
    'Unfriend preserves a shared-group identity pin and denies new private messages',
    () async {
      final store = MemoryChatStore()
        ..agreementVersion = usageAgreementVersion
        ..agreementAcceptedAt = 1;
      store.friends[member.id] = Friend(
        member.id,
        'Member',
        member.certificate,
      );
      final group = ChatGroup(randomId(), owner.id, 'Crew', [
        owner.id,
        member.id,
      ]);
      store.groups[group.id] = group;
      final c = LoopController(store, owner);
      try {
        await c.removeFriend(member.id);
        expect(store.friends[member.id]!.groupContact, true);
        expect(store.social.pendingContacts[member.id], 'remove');
        await expectLater(c.send(member.id, 'hello'), throwsStateError);
        expect(group.members, contains(member.id));
      } finally {
        await c.shutdown();
        c.dispose();
      }
    },
  );
  test(
    'Logout reconciliation is durable, separately scoped from deletion, and retries after connectivity returns',
    () async {
      final records = Records();
      var online = false, sends = 0;
      Future<void> send(Map<String, dynamic> _) async {
        if (!online) throw StateError('Offline');
        sends++;
      }

      Map<String, dynamic> sign(DeviceIdentity id, String address) =>
          OnlineDirectory.logoutTask(id, address);
      final queue = PendingDeletions(
        records,
        send: send,
        sign: sign,
        queueKey: 'logout-test',
      );
      await queue.enqueue(owner, 'wss://relay.example');
      await queue.process();
      expect(sends, 0);
      expect(records.data.containsKey(PendingDeletions.recordKey), false);
      final task =
          (jsonDecode(records.data['logout-test']!) as List).single as Map;
      expect(
        (jsonDecode((task['proof'] as Map)['payload']) as Map)['decision'],
        'logout',
      );
      queue.dispose();
      final reopened = PendingDeletions(
        records,
        send: send,
        sign: sign,
        queueKey: 'logout-test',
      );
      online = true;
      await reopened.process();
      await reopened.process();
      expect(sends, 1);
      expect(jsonDecode(records.data['logout-test']!), isEmpty);
      reopened.dispose();
    },
  );
}
