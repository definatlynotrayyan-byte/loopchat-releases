import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/local_media_cache.dart';
import 'package:loopchat/core/message_receipts.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/server_branding.dart';
import 'package:loopchat/core/social.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/usage_agreement.dart';
import 'package:loopchat/ui/expression_creator.dart';
import 'package:loopchat/ui/loopchat_app.dart';
import 'package:loopchat/ui/message_receipt.dart';
import 'package:loopchat/ui/server_brand_visual.dart';
import 'package:loopchat/ui/server_discovery.dart';

final poster = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

Uint8List animation({
  int width = 1,
  int height = 1,
  int frames = 2,
  int delay = 10,
}) {
  final header = Uint8List.fromList([
    71,
    73,
    70,
    56,
    57,
    97,
    width,
    0,
    height,
    0,
    128,
    0,
    0,
    0,
    0,
    0,
    255,
    255,
    255,
  ]);
  final frame = [
    33,
    249,
    4,
    0,
    delay,
    0,
    0,
    0,
    44,
    0,
    0,
    0,
    0,
    1,
    0,
    1,
    0,
    0,
    2,
    2,
    68,
    1,
    0,
  ];
  return Uint8List.fromList([
    ...header,
    for (var i = 0; i < frames; i++) ...frame,
    59,
  ]);
}

void main() {
  test(
    'Forwarded media gets independent ciphertext, key, nonce and ID with equal verified content',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'loopchat-part2-rekey-',
      );
      final cache = LocalMediaCache(() async => dir);
      final plain = Uint8List.fromList(List.generate(90000, (i) => i % 251));
      final original = await cache.importBytes(plain, 'example.png');
      final copy = await cache.rekey(original, cache, maxBytes: plain.length);
      expect(copy.id, isNot(original.id));
      expect(copy.key, isNot(original.key));
      expect(copy.nonce, isNot(original.nonce));
      expect(copy.sha256, sha256.convert(plain).toString());
      expect(await cache.bytes(copy), plain);
      final originalFile = File(
        '${(await cache.folder(original)).path}/sealed.chunks',
      );
      final copyFile = File('${(await cache.folder(copy)).path}/sealed.chunks');
      expect(
        await copyFile.readAsBytes(),
        isNot(await originalFile.readAsBytes()),
      );
      await cache.remove(original);
      await cache.remove(copy);
      await dir.delete();
    },
  );
  test(
    'Tampered forwarding fails authentication and leaves no partial destination',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'loopchat-part2-tamper-',
      );
      final cache = LocalMediaCache(() async => dir);
      final original = await cache.importBytes(
        Uint8List.fromList(List.filled(90000, 42)),
        'example.bin',
      );
      final file = File('${(await cache.folder(original)).path}/sealed.chunks');
      final sealed = await file.readAsBytes();
      sealed[sealed.length - 1] ^= 1;
      await file.writeAsBytes(sealed);
      await expectLater(cache.rekey(original, cache), throwsA(anything));
      expect(await dir.list().length, 1);
      await cache.remove(original);
      await dir.delete();
    },
  );
  test(
    'Animation validation rejects unsafe timing, shape, excess frames and changed digest',
    () {
      final valid = ServerBrandAnimation(animation(), 'icon');
      expect(
        ServerBrandAnimation.fromJson(valid.toJson(), 'icon').bytes,
        valid.bytes,
      );
      expect(
        ServerBrandAnimation(
          animation(width: 64, height: 16),
          'banner',
        ).bytes.length,
        greaterThan(0),
      );
      for (final value in [
        animation(delay: 0),
        animation(frames: 1),
        animation(frames: 25),
        animation(frames: 5, delay: 100),
      ]) {
        expect(
          () => ServerBrandAnimation(value, 'icon'),
          throwsFormatException,
        );
      }
      expect(
        () => ServerBrandAnimation.fromJson({
          ...valid.toJson(),
          'sha256': '0' * 64,
        }, 'icon'),
        throwsFormatException,
      );
    },
  );
  testWidgets(
    'Actual native crop encoder keeps animated banners at 4:1 with bounded timing',
    (tester) async {
      final a = image.Image(width: 24, height: 24),
          b = image.Image(width: 24, height: 24);
      image.fill(a, color: image.ColorRgba8(240, 20, 20, 255));
      image.fill(b, color: image.ColorRgba8(20, 20, 240, 255));
      final source =
          (image.GifEncoder()
                ..addFrame(a, duration: 30)
                ..addFrame(b, duration: 30))
              .finish()!;
      final result = await tester.runAsync(
        () => createExpression(
          [source],
          size: 64,
          aspectRatio: 4,
          end: .6,
          fps: 6,
          maxBytes: 16384,
        ),
      );
      final decoded = image.decodeGif(result!)!;
      expect(decoded.width, 64);
      expect(decoded.height, 16);
      expect(decoded.numFrames, greaterThan(1));
      expect(
        ServerBrandAnimation(result, 'banner').bytes.length,
        lessThanOrEqualTo(16384),
      );
    },
  );
  testWidgets(
    'Server image pauses in low power, reduced motion, and outside the viewport',
    (tester) async {
      final scroll = ScrollController();
      final moving = ServerBrandAnimation(animation(), 'icon');
      Widget view({bool lowPower = false, bool reduced = false}) => MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            size: const Size(800, 600),
            disableAnimations: reduced,
          ),
          child: Scaffold(
            body: SizedBox(
              height: 200,
              child: ListView(
                controller: scroll,
                scrollCacheExtent: const ScrollCacheExtent.pixels(1000),
                children: [
                  ServerBrandVisual(
                    poster: ServerBrandImage(poster, 'icon'),
                    animation: moving,
                    active: true,
                    lowPower: lowPower,
                    width: 48,
                    height: 48,
                  ),
                  const SizedBox(height: 800),
                ],
              ),
            ),
          ),
        ),
      );
      Uint8List shown() {
        final p = tester.widget<Image>(find.byType(Image).first).image;
        return ((p is ResizeImage ? p.imageProvider : p) as MemoryImage).bytes;
      }

      await tester.pumpWidget(view());
      await tester.pump();
      await tester.pump();
      expect(shown(), moving.bytes);
      scroll.jumpTo(400);
      await tester.pump();
      await tester.pump();
      if (find.byType(Image).evaluate().isEmpty) {
        expect(
          find.byType(ServerBrandVisual),
          findsNothing,
          reason: 'Disposing an offscreen tile also releases its decoder.',
        );
      } else {
        expect(shown(), poster);
      }
      scroll.jumpTo(0);
      await tester.pumpWidget(view(lowPower: true));
      await tester.pump();
      expect(shown(), poster);
      await tester.pumpWidget(view(reduced: true));
      await tester.pump();
      expect(shown(), poster);
      await tester.pumpWidget(const SizedBox());
      scroll.dispose();
    },
  );
  testWidgets(
    'Three real consecutive outgoing messages use one accurate, keyboard-accessible receipt',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final identity = DeviceIdentity.generate(), peer = 'b' * 64;
      final store = MemoryChatStore()
        ..agreementVersion = usageAgreementVersion
        ..agreementAcceptedAt = 1;
      store.friends[peer] = Friend(peer, 'ExampleUser', identity.certificate);
      store.social.permissions[peer] = DmPermission.accepted;
      store.social.notificationPromptDismissed = true;
      for (var i = 0; i < 3; i++) {
        store.messages.add(
          ChatMessage(
            id: randomId(),
            peerId: peer,
            senderId: identity.id,
            text: 'Example message $i',
            timestamp: 1792000000000 + i * 1000,
            timelineOrder: i + 1,
            delivery: Delivery.delivered,
            seenAt: i < 2 ? 1792000009000 : null,
          ),
        );
      }
      final c = LoopController(store, identity);
      await tester.pumpWidget(LoopChatApp(controller: c));
      await tester.pumpAndSettle();
      await tester.tap(find.text('ExampleUser').first);
      await tester.pumpAndSettle();
      expect(find.byType(MessageReceipt), findsOneWidget);
      var receipt = tester.widget<MessageReceipt>(find.byType(MessageReceipt));
      expect(receipt.scope.messages.length, 3);
      expect(receipt.scope.state, ReceiptState.delivered);
      store.messages.last.seenAt = 1792000010000;
      c.notifyListeners();
      await tester.pumpAndSettle();
      receipt = tester.widget<MessageReceipt>(find.byType(MessageReceipt));
      expect(receipt.scope.state, ReceiptState.seen);
      final ink = find
          .descendant(
            of: find.byType(MessageReceipt),
            matching: find.byType(InkResponse),
          )
          .first;
      Focus.of(tester.element(ink)).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(ReceiptDetails), findsOneWidget);
      expect(find.text('ExampleUser'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(c.shutdown);
      c.dispose();
    },
  );
  testWidgets(
    'Discovery uses real query, pagination, hide and review result workflows',
    (tester) async {
      final calls = <(String, Map<String, dynamic>)>[];
      Map<String, dynamic>? choice;
      Map<String, dynamic> row(String name) => {
        'id': name,
        'name': name,
        'description': 'Example public community',
        'members': 2,
        'category': 'study',
        'tags': <String>[],
      };
      Future<Map<String, dynamic>> call(
        String op,
        Map<String, dynamic> data,
      ) async {
        calls.add((op, Map.of(data)));
        if (op == 'discover') {
          return {
            'servers': [row(data['offset'] == 0 ? 'Example A' : 'Example B')],
            'more': data['offset'] == 0,
          };
        }
        return {};
      }

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  choice = await showServerDiscovery(ctx, call);
                },
                child: const Text('Discover'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Discover'));
      await tester.pumpAndSettle();
      expect(find.text('Example A'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'study');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(calls.last.$2['query'], 'study');
      await tester.tap(find.text('Load more'));
      await tester.pumpAndSettle();
      expect(calls.last.$2['offset'], 1);
      await tester.tap(find.byTooltip('Listing actions').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Hide server'));
      await tester.pumpAndSettle();
      expect(calls.last.$1, 'discovery-hide');
      expect(find.text('Example A'), findsNothing);
      await tester.tap(find.text('Review & join').first);
      await tester.pumpAndSettle();
      expect(choice?['name'], 'Example B');
    },
  );
}
