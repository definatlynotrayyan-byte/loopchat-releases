import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/profile.dart';
import 'package:loopchat/core/social.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/connection_config.dart';
import 'package:loopchat/platform/online_directory.dart';
import 'package:loopchat/platform/member_contacts.dart';
import 'package:loopchat/platform/mailbox_engine.dart';
import 'package:loopchat/platform/profile_sync.dart';

void main() {
  test(
    'LIVE public relay: shared member profile, absent-recipient DM, original time and signed receipts without friendship',
    () async {
      final a = DeviceIdentity.generate(), b = DeviceIdentity.generate();
      final ad = OnlineDirectory(a, defaultRelayUrl),
          bd = OnlineDirectory(b, defaultRelayUrl);
      final sa = MemoryChatStore(),
          sb = MemoryChatStore(),
          stamp = randomId().substring(0, 8).toLowerCase().replaceAll('-', 'a');
      final an = 'check_a_$stamp', bn = 'check_b_$stamp', server = randomId();
      var registeredA = false, registeredB = false, created = false;
      final temp = await Directory.systemTemp.createTemp('member-live-');
      final ac = MemberContacts(sa, a, ad, () {}),
          bc = MemberContacts(sb, b, bd, () {});
      final ap = ProfileSync(sa, a, ad, root: () async => temp, changed: () {}),
          bp = ProfileSync(sb, b, bd, root: () async => temp, changed: () {});
      MailboxEngine engine(
        ChatStore store,
        DeviceIdentity id,
        OnlineDirectory dir,
      ) => MailboxEngine(
        store,
        id,
        dir,
        received: (_) {},
        changed: () {},
        live: (_) => false,
        resolveContact: () => (id.id == a.id ? ac : bc).sync(),
      );
      MailboxEngine? sender, receiver, returning;
      try {
        await ad.register(an);
        registeredA = true;
        await bd.register(bn);
        registeredB = true;
        await ad.call('community', {
          'op': 'create',
          'id': server,
          'name': 'Test $stamp',
          'description': 'Synthetic release verification',
          'public': true,
          'template': 'gaming',
        });
        created = true;
        await bd.call('community', {'op': 'join', 'server': server});
        await ac.open(b.id, server: server, message: true);
        await bc.sync();
        expect(sa.friends[b.id]!.groupContact, true);
        expect(sb.friends[a.id]!.groupContact, true);
        expect(await ad.sync(), isEmpty);
        expect(await bd.sync(), isEmpty);
        final image = MediaAsset(
          'profile.gif',
          base64Decode(
            'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
          ),
        );
        sa.profileName = 'Test $stamp';
        sa.profile = UserProfile(
          handle: an,
          about: 'Public test bio $stamp',
          avatar: image,
          banner: image,
        );
        sa.privateNote = 'Synthetic private note, never share';
        await ap.sync(peer: b.id);
        await bp.sync(peer: a.id);
        expect(sb.friends[a.id]!.profile.about, sa.profile.about);
        expect(sb.friends[a.id]!.profile.avatar!.bytes, image.bytes);
        expect(sb.friends[a.id]!.profile.banner!.bytes, image.bytes);
        final sentAt = DateTime.now().millisecondsSinceEpoch;
        final message = ChatMessage(
          id: randomId(),
          peerId: b.id,
          senderId: a.id,
          text: 'Synthetic offline member DM',
          timestamp: sentAt,
        );
        sa.messages.add(message);
        sa.social.permissions[b.id] = DmPermission.accepted;
        sender = engine(sa, a, ad);
        await sender.sendPending();
        expect(message.delivery, Delivery.sent);
        await sender.close();
        expect(sb.messages, isEmpty);
        receiver = engine(sb, b, bd);
        await receiver.sync();
        expect(sb.messages.single.text, message.text);
        expect(sb.messages.single.timestamp, sentAt);
        expect(sb.social.permissions[a.id], DmPermission.pending);
        sb.messages.single
          ..seenAt = DateTime.now().millisecondsSinceEpoch
          ..readReceiptPending = true;
        await receiver.sync();
        await receiver.close();
        returning = engine(sa, a, ad);
        await returning.sync();
        expect(message.delivery, Delivery.delivered);
        expect(message.seenAt, isNotNull);
        await File(
          '../reports/v0262-live-member-verification.json',
        ).writeAsString(
          jsonEncode({
            'passed': true,
            'kind':
                'Actual public HTTPS, real recipient-encrypted signed profiles and mail, independent synthetic identities; not a physical device or notification test',
            'mutualFriendshipRequired': false,
            'avatarBannerBioVerified': true,
            'recipientAbsentAtSend': true,
            'originalTimestampPreserved': true,
            'signedDeliveryAndReadVerified': true,
          }),
        );
      } finally {
        await sender?.close();
        await receiver?.close();
        await returning?.close();
        await ap.close();
        await bp.close();
        try {
          if (created) {
            final current = await ad.call('community', {
              'op': 'get',
              'server': server,
            });
            await ad.call('community', {
              'op': 'delete',
              'server': server,
              'revision': current['server']['revision'],
            });
          }
        } finally {
          try {
            if (registeredA) await ad.call('unregister', {});
          } finally {
            try {
              if (registeredB) await bd.call('unregister', {});
            } finally {
              ad.close();
              bd.close();
              await temp.delete(recursive: true);
            }
          }
        }
      }
    },
    skip: Platform.environment['LOOPCHAT_LIVE_MEMBER_TEST'] != '1',
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
