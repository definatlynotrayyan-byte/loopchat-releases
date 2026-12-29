import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/platform/gif_catalog.dart';
import 'package:loopchat/ui/community_screen.dart';
import 'package:loopchat/ui/gif_picker.dart';
import 'gif_test.dart' show gif, bookmark, result;

class _Controller extends LoopController {
  _Controller(super.store, super.identity);
  @override
  bool get onlineNameRegistered => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Server GIF picker sends, favorites, preserves draft and requires consent to load received GIFs',
    (tester) async {
      tester.view.physicalSize = const Size(800, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final identity = DeviceIdentity.generate(), store = MemoryChatStore();
      final server = randomId(), channel = randomId(), peer = 'b' * 64;
      const permissions = ['view', 'history', 'send', 'upload'];
      store.social.communities['features'] = ['media-v1'];
      store.social.communities['servers'] = {
        server: {
          'id': server,
          'owner': identity.id,
          'name': 'Friends',
          'description': '',
          'revision': 1,
          'public': false,
          'rules': '',
          'rulesVersion': 1,
          'permissions': permissions,
          'members': {
            identity.id: {'roles': [], 'name': 'Alex', 'username': 'alex'},
            peer: {'roles': [], 'name': 'Sam', 'username': 'sam'},
          },
          'roles': {
            'everyone': {
              'id': 'everyone',
              'name': 'Everyone',
              'position': 0,
              'allow': permissions,
              'deny': [],
            },
          },
          'categories': <String, dynamic>{},
          'channels': {
            channel: {
              'id': channel,
              'name': 'general',
              'type': 'text',
              'topic': '',
              'slowMode': 0,
              'category': null,
              'overrides': <String, dynamic>{},
              'permissions': permissions,
            },
          },
        },
      };
      store.messages.add(
        ChatMessage(
          id: randomId(),
          peerId: peer,
          senderId: peer,
          groupId: channel,
          communityServerId: server,
          text: bookmark.page,
          timestamp: 1,
          gif: bookmark,
          delivery: Delivery.delivered,
        ),
      );
      final hits = <Uri>[];
      final catalog = GifCatalog(
        proxy: 'https://relay.example.org',
        fetch: (uri, limit) async {
          hits.add(uri);
          if (uri.host == 'relay.example.org') {
            return Uint8List.fromList(
              utf8.encode(
                jsonEncode({
                  'results': [result()],
                  'next': '',
                }),
              ),
            );
          }
          return gif.bytes;
        },
      );
      final controller = _Controller(store, identity);
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: CommunityScreen(
              controller: controller,
              initialChannel: channel,
              gifCatalog: catalog,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(RemoteGifPreview), findsOneWidget);
        expect(
          hits,
          isEmpty,
          reason: 'Received media never contacts its provider before consent',
        );
        await tester.tap(find.byTooltip('Add GIF to Favorites'));
        await tester.pumpAndSettle();
        expect(store.gifs.onlineFavorites[bookmark.id]!.sameAs(bookmark), true);
        await tester.enterText(
          find.byKey(const Key('communityComposer')),
          'Keep this draft',
        );
        await tester.tap(find.byTooltip('Emoji & GIFs'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('GIFs').first);
        await tester.pumpAndSettle();
        expect(find.byType(GifPicker), findsOneWidget);
        final send = find.descendant(
          of: find.byType(GifPicker),
          matching: find.byTooltip('Send GIF'),
        );
        expect(send, findsOneWidget);
        await tester.tap(send);
        await tester.pumpAndSettle();
        expect(store.messages.last.gif!.sameAs(bookmark), true);
        expect(store.messages.last.communityServerId, server);
        expect(store.messages.last.groupId, channel);
        expect(
          tester
              .widget<TextField>(find.byKey(const Key('communityComposer')))
              .controller!
              .text,
          'Keep this draft',
        );
        expect(find.byType(GifPicker), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(controller.shutdown);
        controller.dispose();
      }
    },
  );
}
