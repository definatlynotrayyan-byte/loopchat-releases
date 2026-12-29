import 'package:loopchat/controller.dart';
import 'package:loopchat/core/usage_agreement.dart';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/social.dart';
import 'package:loopchat/core/profile.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/platform/member_contacts.dart';
import 'package:loopchat/platform/online_directory.dart';
import 'package:loopchat/platform/mailbox_engine.dart';
import 'package:loopchat/platform/profile_sync.dart';
import 'mailbox_test.dart' show TestDirectory, FailingMailboxStore;
import 'v025_profile_sync_test.dart' show ProfileDirectoryFixture;

class _Contacts extends OnlineDirectory {
  List<Map<String, dynamic>> rows;
  int version = 1;
  _Contacts(DeviceIdentity who, this.rows) : super(who, 'wss://relay.example');
  @override
  Future<Map<String, dynamic>> call(
    String action,
    Map<String, dynamic> data,
  ) async => {'contacts': rows, 'version': version};
}

void main() {
  late DeviceIdentity a, b;
  setUpAll(() async {
    final rows =
        jsonDecode(
              await File(
                '../.tools/directory-test-identities.json',
              ).readAsString(),
            )
            as List;
    a = DeviceIdentity.fromJson(Map<String, dynamic>.from(rows[0]));
    b = DeviceIdentity.fromJson(Map<String, dynamic>.from(rows[1]));
  });
  test(
    'Introductions pin keys, keep friend state distinct, persist permissions and roll back failed saves',
    () async {
      final store = FailingMailboxStore(),
          dir = _Contacts(a, [
            {
              'identity': b.id,
              'certificate': b.certificate,
              'username': 'maya',
              'name': 'Maya',
              'dm': false,
            },
          ]);
      final contacts = MemberContacts(store, a, dir, () {});
      store.fail = true;
      await expectLater(contacts.sync(), throwsStateError);
      expect(store.friends, isEmpty);
      expect(store.social.memberContacts, isEmpty);
      store.fail = false;
      await contacts.sync();
      expect(store.friends[b.id]!.groupContact, isTrue);
      expect(store.social.memberContacts[b.id], false);
      dir.version++;
      dir.rows.single['dm'] = true;
      await contacts.sync();
      expect(
        SocialState.fromJson(
          jsonDecode(jsonEncode(store.social.toJson())),
        ).memberContacts[b.id],
        true,
      );
      dir.version = 1;
      dir.rows.single['dm'] = false;
      await contacts.sync();
      expect(
        store.social.memberContacts[b.id],
        true,
        reason: 'Late profile-only response must not downgrade a DM',
      );
      dir.version = 2;
      dir.rows.single['certificate'] = a.certificate;
      await expectLater(contacts.sync(), throwsFormatException);
      expect(store.friends[b.id]!.certificate, b.certificate);
    },
  );
  test(
    'Cached friends and introduced DMs open without an internet registration',
    () async {
      final store = MemoryChatStore();
      store.agreementVersion = usageAgreementVersion;
      store.agreementAcceptedAt = 1;
      store.friends[b.id] = Friend(b.id, 'Maya', b.certificate);
      final controller = LoopController(store, a);
      await controller.openMemberContact(b.id, message: true);
      store.friends[b.id]!.groupContact = true;
      store.social.memberContacts[b.id] = true;
      await controller.openMemberContact(b.id, message: true);
      expect(controller.onlineNameRegistered, false);
      controller.dispose();
    },
  );
  test(
    'Non-friend DM persists while recipient is absent, becomes a request and preserves timestamp/receipts',
    () async {
      final sa = MemoryChatStore(),
          sb = MemoryChatStore(),
          rows = <String, List<Map<String, dynamic>>>{};
      sa.friends[b.id] = Friend(b.id, 'Maya', b.certificate)
        ..groupContact = true;
      sa.social.memberContacts[b.id] = true;
      sa.social.permissions[b.id] = DmPermission.accepted;
      final original = ChatMessage(
        id: randomId(),
        peerId: b.id,
        senderId: a.id,
        text: 'Read this when you return',
        timestamp: 123456,
      );
      sa.messages.add(original);
      MailboxEngine engine(
        ChatStore store,
        DeviceIdentity who, {
        Future<void> Function()? resolve,
      }) => MailboxEngine(
        store,
        who,
        TestDirectory(who, rows),
        received: (_) {},
        changed: () {},
        live: (_) => false,
        resolveContact: resolve,
      );
      final sender = engine(sa, a);
      await sender.sync();
      await sender.close();
      expect(original.delivery, Delivery.sent);
      expect(sb.messages, isEmpty);
      final receiver = engine(
        sb,
        b,
        resolve: () async {
          sb.friends[a.id] = Friend(a.id, 'Alex', a.certificate)
            ..groupContact = true;
          sb.social.memberContacts[a.id] = true;
        },
      );
      await receiver.sync();
      expect(sb.messages.single.text, original.text);
      expect(sb.messages.single.timestamp, 123456);
      expect(sb.social.permissions[a.id], DmPermission.pending);
      expect(sb.friends[a.id]!.groupContact, isTrue);
      await receiver.close();
      final returning = engine(sa, a);
      await returning.sync();
      expect(original.delivery, Delivery.delivered);
      await returning.close();
    },
  );
  test(
    'Profile-only members cannot send DMs; disabled message requests reject a valid introduced sender',
    () async {
      final store = MemoryChatStore(),
          rows = <String, List<Map<String, dynamic>>>{};
      store.friends[a.id] = Friend(a.id, 'Alex', a.certificate)
        ..groupContact = true;
      store.social.memberContacts[a.id] = false;
      final message = {
        'id': randomId(),
        'type': 'message',
        'text': 'Hello',
        'time': 100,
      };
      // Use the ordinary sender engine to produce a real signed encrypted packet.
      final source = MemoryChatStore();
      source.friends[b.id] = Friend(b.id, 'Maya', b.certificate)
        ..groupContact = true;
      source.social.memberContacts[b.id] = true;
      source.messages.add(
        ChatMessage(
          id: message['id'] as String,
          peerId: b.id,
          senderId: a.id,
          text: 'Hello',
          timestamp: 100,
        ),
      );
      final sender = MailboxEngine(
        source,
        a,
        TestDirectory(a, rows),
        received: (_) {},
        changed: () {},
        live: (_) => false,
      );
      await sender.sync();
      await sender.close();
      final packet = Map<String, dynamic>.from(rows[b.id]!.single)
        ..addAll({'receivedAt': 101, 'sequence': 1});
      final target = MailboxEngine(
        store,
        b,
        TestDirectory(b, rows),
        received: (_) {},
        changed: () {},
        live: (_) => false,
      );
      expect(await target.receivePushed(packet), false);
      expect(store.messages, isEmpty);
      store.social.memberContacts[a.id] = true;
      store.social.allowMessageRequests = false;
      expect(await target.receivePushed(packet), true);
      expect(store.messages, isEmpty);
      expect(store.social.mailboxReplies.values.single['status'], 'rejected');
      await target.close();
    },
  );
  test(
    'Shared-member profiles are still recipient encrypted, verify exact media and never share private notes',
    () async {
      final dir = await Directory.systemTemp.createTemp('member-profile-');
      final sa = MemoryChatStore(),
          sb = MemoryChatStore(),
          profiles = <String, Map<String, dynamic>>{};
      sa.friends[b.id] = Friend(b.id, 'Maya', b.certificate)
        ..groupContact = true;
      sb.friends[a.id] = Friend(a.id, 'Alex', a.certificate)
        ..groupContact = true;
      sa.social.memberContacts[b.id] = false;
      sb.social.memberContacts[a.id] = false;
      final avatar = MediaAsset(
        'avatar.gif',
        base64Decode(
          'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
        ),
      );
      sa.profile = UserProfile(
        handle: 'alex',
        about: 'My server bio',
        avatar: avatar,
        banner: avatar,
      );
      sa.profileName = 'Alex';
      sa.privateNote = 'Never expose this private note';
      final send = ProfileSync(
        sa,
        a,
        ProfileDirectoryFixture(a, profiles),
        root: () async => dir,
        changed: () {},
      );
      final receive = ProfileSync(
        sb,
        b,
        ProfileDirectoryFixture(b, profiles),
        root: () async => dir,
        changed: () {},
      );
      try {
        await send.sync(peer: b.id);
        await send.close();
        expect(jsonEncode(profiles), isNot(contains('My server bio')));
        expect(jsonEncode(profiles), isNot(contains(sa.privateNote)));
        await receive.sync(peer: a.id);
        expect(sb.friends[a.id]!.profile.about, sa.profile.about);
        expect(sb.friends[a.id]!.profile.avatar!.bytes, avatar.bytes);
        expect(sb.friends[a.id]!.profile.banner!.bytes, avatar.bytes);
        expect(sb.friends[a.id]!.groupContact, isTrue);
        expect(sb.messages, isEmpty);
      } finally {
        await send.close();
        await receive.close();
        await dir.delete(recursive: true);
      }
    },
  );
}
