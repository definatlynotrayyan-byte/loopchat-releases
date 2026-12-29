import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/profile.dart';
import 'package:loopchat/core/color_effect.dart';
import 'package:loopchat/core/avatar_ring.dart';
import 'package:loopchat/core/session.dart';
import 'package:loopchat/core/gifs.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/platform/socket_link.dart';
import 'package:loopchat/ui/account_screen.dart';
import 'package:loopchat/ui/profile_widgets.dart';

class SlowStore extends MemoryChatStore {
  Completer<void>? gate;
  @override
  Future<void> save() async {
    await gate?.future;
  }
}

final gif = MediaAsset(
  'hello.gif',
  base64Decode('R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7'),
);
Future<void> waitFor(bool Function() ready) async {
  final end = DateTime.now().add(const Duration(seconds: 15));
  while (!ready()) {
    if (DateTime.now().isAfter(end)) {
      throw TimeoutException('Condition not reached');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  late DeviceIdentity alice, bob;
  setUpAll(() {
    alice = DeviceIdentity.generate();
    bob = DeviceIdentity.generate();
  });
  test(
    'Old profiles retain media and handle color; independent background survives a round trip',
    () {
      final original = UserProfile(
        handle: 'alice',
        handleColor: 0xffb7a1ff,
        avatar: gif,
      );
      final legacy = original.toJson()
        ..remove('backgroundColor')
        ..remove('appearance');
      final restored = UserProfile.fromJson(legacy);
      expect(restored.handleColor, 0xffb7a1ff);
      expect(restored.backgroundColor, 0xff203b3e);
      expect(restored.avatar!.bytes, gif.bytes);
      expect(
        restored
            .metadata(includeBackground: false, includeAppearance: false)
            .length,
        9,
      );
      expect(
        restored
            .metadata(includeBackground: false)
            .containsKey('backgroundColor'),
        false,
      );
      restored.backgroundColor = 0xff87baff;
      final updated = UserProfile.fromJson(restored.toJson());
      expect(updated.backgroundColor, 0xff87baff);
      expect(updated.handleColor, 0xffb7a1ff);
      expect(
        () => UserProfile.fromJson({...legacy, 'backgroundColor': 7}),
        throwsFormatException,
      );
    },
  );
  test(
    'Media rejects executable files, oversize blobs and changed hashes; profile excludes private fields',
    () {
      expect(
        () => MediaAsset('app.exe', [77, 90, 0, 1]),
        throwsFormatException,
      );
      expect(
        () => MediaAsset('huge.gif', List.filled(MediaAsset.maxBytes + 1, 0)),
        throwsFormatException,
      );
      final encoded = gif.toJson()..['hash'] = '0' * 64;
      expect(() => MediaAsset.fromJson(encoded), throwsFormatException);
      final profile = UserProfile(
        handle: 'alice',
        about: 'On the road',
        shape: AvatarShape.pentagon,
        avatar: gif,
      );
      expect(
        UserProfile.fromJson(profile.toJson()).shape,
        AvatarShape.pentagon,
      );
      expect(profile.metadata().containsKey('privateNote'), false);
      expect(
        () => UserProfile.fromJson({...profile.toJson(), 'zoom': double.nan}),
        throwsFormatException,
      );
    },
  );

  group('ACTUAL encrypted media over local TCP; no physical Bluetooth devices', () {
    late PeerSession a, b;
    late MemoryChatStore sa, sb;
    late ServerSocket server;
    Future<void> trust() async {
      await b.accept();
      await waitFor(() => a.stage == FriendStage.verifying);
      await a.confirmCode(true);
      await b.confirmCode(true);
      await waitFor(
        () => a.stage == FriendStage.trusted && b.stage == FriendStage.trusted,
      );
    }

    setUp(() async {
      sa = MemoryChatStore()
        ..profileName = 'Alice'
        ..profile = UserProfile(
          handle: 'alice',
          about: 'Road trip',
          backgroundColor: 0xff87baff,
          cardColor: 0xff123456,
          avatarColor: 0xffabcdef,
          cardEffect: const ColorEffect(
            mode: ColorMode.ambient,
            secondColor: 0xff654321,
            extraColors: [0xff204060, 0xff80a0c0],
          ),
          ring: const AvatarRing(style: RingStyle.hacker, color: 0xff00ee66),
          avatar: gif,
          banner: gif,
        )
        ..privateNote = 'NEVER SEND THIS SECRET NOTE';
      sb = SlowStore()
        ..profileName = 'Bob'
        ..profile = UserProfile(handle: 'bob');
      server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = server.first;
      final socketA = await Socket.connect(
        InternetAddress.loopbackIPv4,
        server.port,
      );
      final socketB = await accepted;
      a = PeerSession(SocketPacketLink(socketA, 'test:alice', true), alice, sa);
      b = PeerSession(SocketPacketLink(socketB, 'test:bob', false), bob, sb);
      await Future.wait([a.start(requestFriend: true), b.start()]);
      await waitFor(() => b.stage == FriendStage.incoming);
    });
    tearDown(() async {
      await a.close();
      await b.close();
      await server.close();
    });
    test(
      'Profiles and GIF delivery retain original bytes; private note is never shared',
      () async {
        await trust();
        await waitFor(() => sb.friends[alice.id]!.profile.avatar != null);
        expect(sb.friends[alice.id]!.profile.about, 'Road trip');
        expect(sb.friends[alice.id]!.profile.backgroundColor, 0xff87baff);
        expect(sb.friends[alice.id]!.profile.cardColor, 0xff123456);
        expect(sb.friends[alice.id]!.profile.avatarColor, 0xffabcdef);
        expect(
          sb.friends[alice.id]!.profile.cardEffect.secondColor,
          0xff654321,
        );
        expect(sb.friends[alice.id]!.profile.avatar!.bytes, gif.bytes);
        expect(sb.friends[alice.id]!.profile.ring.style, RingStyle.hacker);
        expect(sb.friends[alice.id]!.profile.ring.color, 0xff00ee66);
        expect(sb.friends[alice.id]!.profile.cardEffect.extraColors, [
          0xff204060,
          0xff80a0c0,
        ]);
        expect(
          jsonEncode(sb.friends[alice.id]!.toJson()),
          isNot(contains(sa.privateNote)),
        );
        final message = ChatMessage(
          id: randomId(),
          peerId: bob.id,
          senderId: alice.id,
          text: '😀',
          timestamp: 1,
          media: gif,
        );
        sa.messages.add(message);
        await a.sendMessage(message);
        await waitFor(() => message.delivery == Delivery.delivered);
        expect(sb.messages.single.media!.bytes, gif.bytes);
        expect(sb.messages.single.text, '😀');
      },
    );
    test(
      'ACTUAL TLS over local TCP: GIF bookmarks in DMs/groups and old-peer text fallback',
      () async {
        await trust();
        final bookmark = GifBookmark(
          '123',
          'Wave',
          'https://klipy.com/gifs/wave',
        );
        final group = ChatGroup(randomId(), alice.id, 'Friends', [
          alice.id,
          bob.id,
        ]);
        sa.groups[group.id] = group;
        await a.sendGroup(group);
        for (final groupId in [null, group.id]) {
          final message = ChatMessage(
            id: randomId(),
            peerId: bob.id,
            senderId: alice.id,
            text: bookmark.page,
            timestamp: 3,
            groupId: groupId,
            gif: bookmark,
          );
          sa.messages.add(message);
          await a.sendMessage(message);
          await waitFor(() => message.delivery == Delivery.delivered);
          expect(sb.messages.last.gif!.sameAs(bookmark), true);
          expect(sb.messages.last.groupId, groupId);
          final replay = {...message.toJson()};
          expect(ChatMessage.fromJson(replay).gif!.sameAs(bookmark), true);
        }
        a.supportsGifs = false;
        b.supportsGifs = false;
        final fallback = ChatMessage(
          id: randomId(),
          peerId: bob.id,
          senderId: alice.id,
          text: bookmark.page,
          timestamp: 4,
          gif: bookmark,
        );
        sa.messages.add(fallback);
        await a.sendMessage(fallback);
        await waitFor(() => fallback.delivery == Delivery.delivered);
        expect(sb.messages.last.gif, isNull);
        expect(sb.messages.last.text, bookmark.page);
      },
    );
    test(
      'ACTUAL TLS: malformed GIF reference closes channel without saving a message',
      () async {
        await trust();
        await a.channel.send({
          'type': 'message',
          'id': randomId(),
          'text': 'Wave',
          'time': 3,
          'reply': null,
          'group': null,
          'gif': {
            'id': '123',
            'title': 'Wave',
            'page': 'https://localhost/private',
          },
        });
        await waitFor(() => b.stage == FriendStage.closed);
        expect(sb.messages, isEmpty);
      },
    );
    test(
      'Concurrent profile update and attachment cannot consume each other’s media',
      () async {
        await trust();
        final message = ChatMessage(
          id: randomId(),
          peerId: bob.id,
          senderId: alice.id,
          text: 'Same GIF',
          timestamp: 2,
          media: gif,
        );
        sa.messages.add(message);
        await Future.wait([
          a.sendProfile(),
          a.sendMessage(message),
          a.sendProfile(),
        ]);
        await waitFor(
          () =>
              message.delivery == Delivery.delivered &&
              sb.friends[alice.id]!.profile.banner != null,
        );
        expect(a.stage, FriendStage.trusted);
        expect(b.stage, FriendStage.trusted);
      },
    );
    test(
      'Older peer gets bounded legacy profile without appearance fields',
      () async {
        await trust();
        await waitFor(() => sb.friends[alice.id]!.profile.avatar != null);
        a.supportsAppearance = false;
        b.supportsAppearance = false;
        await a.sendProfile();
        await waitFor(
          () => sb.friends[alice.id]!.profile.cardColor == 0xff202125,
        );
        expect(b.stage, FriendStage.trusted);
        expect(sb.friends[alice.id]!.profile.avatarColor, 0xff87baff);
      },
    );
    test(
      'Appearance-v1 peer gets two colors and no outline; channel stays trusted',
      () async {
        await trust();
        await waitFor(() => sb.friends[alice.id]!.profile.avatar != null);
        a.supportsRichAppearance = false;
        b.supportsRichAppearance = false;
        await a.sendProfile();
        await waitFor(
          () => sb.friends[alice.id]!.profile.cardEffect.extraColors.isEmpty,
        );
        expect(sb.friends[alice.id]!.profile.ring.style, RingStyle.classic);
        expect(
          sb.friends[alice.id]!.profile.cardEffect.secondColor,
          0xff654321,
        );
        expect(sb.friends[alice.id]!.profile.avatar!.bytes, gif.bytes);
        expect(a.stage, FriendStage.trusted);
        expect(b.stage, FriendStage.trusted);
      },
    );
    test(
      'Malformed appearance closes authenticated channel without replacing saved profile',
      () async {
        await trust();
        await waitFor(() => sb.friends[alice.id]!.profile.avatar != null);
        final before = sb.friends[alice.id]!.profile;
        await a.channel.send({
          'type': 'profile',
          'name': 'Alice',
          'profile': {
            ...UserProfile(handle: 'alice').metadata(),
            'appearance': {'card': -1},
          },
        });
        await waitFor(() => b.stage == FriendStage.closed);
        expect(sb.friends[alice.id]!.profile, same(before));
      },
    );
    test(
      'Incoming rate/queue remains bounded while disk persistence is stalled',
      () async {
        await trust();
        await waitFor(() => sb.friends[alice.id]!.profile.avatar != null);
        final slow = sb as SlowStore, gate = Completer<void>();
        slow.gate = gate;
        try {
          for (var i = 0; i < 351; i++) {
            await a.channel.send({
              'type': 'profile',
              'name': 'Alice',
              'profile': UserProfile(handle: 'alice').metadata(),
            });
          }
          await waitFor(() => b.stage == FriendStage.closed);
          expect(b.lastError, contains('Incoming queue/rate exceeded'));
        } finally {
          slow.gate = null;
          gate.complete();
        }
      },
    );
    test('Media before verification is rejected', () async {
      await a.channel.send({
        'type': 'asset-start',
        'id': gif.id,
        'name': gif.name,
        'mime': gif.mime,
        'length': gif.bytes.length,
      });
      await waitFor(() => b.stage == FriendStage.closed);
      expect(sb.messages, isEmpty);
      expect(sb.friends, isEmpty);
    });
    test(
      'Out-of-order chunks close the authenticated connection without saving a message',
      () async {
        await trust();
        await waitFor(() => sb.friends[alice.id]!.profile.banner != null);
        await a.channel.send({
          'type': 'asset-start',
          'id': gif.id,
          'name': gif.name,
          'mime': gif.mime,
          'length': gif.bytes.length,
        });
        await a.channel.send({
          'type': 'asset-chunk',
          'id': gif.id,
          'offset': 123,
          'data': base64Encode(gif.bytes),
        });
        await waitFor(() => b.stage == FriendStage.closed);
        expect(sb.messages, isEmpty);
      },
    );
    test(
      'Oversize transfer allocation is rejected before receiving bytes',
      () async {
        await trust();
        await a.channel.send({
          'type': 'asset-start',
          'id': gif.id,
          'name': gif.name,
          'mime': gif.mime,
          'length': MediaAsset.maxBytes + 1,
        });
        await waitFor(() => b.stage == FriendStage.closed);
        expect(sb.messages, isEmpty);
      },
    );
  });

  testWidgets(
    'SIMULATED interface: sign-up requires a password for returning accounts',
    (tester) async {
      String? result;
      await tester.pumpWidget(
        AccountScreen(
          onSubmit: (name, password) async {
            result = '$name:$password';
          },
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('accountUsername')),
        'road_trip',
      );
      expect(find.byType(Switch), findsNothing);
      await tester.enterText(
        find.byKey(const Key('accountPassword')),
        'example-pass-123',
      );
      await tester.enterText(
        find.byKey(const Key('accountConfirm')),
        'example-pass-123',
      );
      await tester.ensureVisible(find.text('Create account'));
      await tester.tap(find.text('Create account'));
      await tester.pumpAndSettle();
      expect(result, 'road_trip:example-pass-123');
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'SIMULATED profile editor: circle default, shape/color/About Me/private note can be saved',
    (tester) async {
      UserProfile? saved;
      String? note;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ProfileEditor(
                name: 'Alice',
                note: '',
                profile: UserProfile(handle: 'alice'),
                onSave: (_, p, n) async {
                  saved = p;
                  note = n;
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'circle'))
            .selected,
        true,
      );
      await tester.tap(find.text('pentagon'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('profileAbout')));
      await tester.enterText(
        find.byKey(const Key('profileAbout')),
        'On a road trip.',
      );
      await tester.ensureVisible(find.byKey(const Key('privateNote')));
      await tester.enterText(
        find.byKey(const Key('privateNote')),
        'Only for me',
      );
      await tester.ensureVisible(find.text('Save profile'));
      await tester.tap(find.text('Save profile'));
      await tester.pumpAndSettle();
      expect(saved!.shape, AvatarShape.pentagon);
      expect(saved!.about, 'On a road trip.');
      expect(note, 'Only for me');
      expect(tester.takeException(), isNull);
    },
  );
}
