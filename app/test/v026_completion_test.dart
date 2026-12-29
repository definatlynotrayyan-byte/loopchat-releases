import 'support/fonts.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:loopchat/core/chat_controls.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/mailbox_crypto.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/reaction_visual.dart';
import 'package:loopchat/core/social.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/ui/expression_creator.dart';
import 'package:loopchat/ui/reaction_picker.dart';

class _FailingStore extends MemoryChatStore {
  bool fail = false;
  @override
  Future<void> save() async {
    if (fail) throw StateError('Simulated disk failure');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    for (final font in {
      'Segoe UI': uiFont,
      'MaterialIcons':
          iconsFont,
    }.entries) {
      final loader = FontLoader(font.key)
        ..addFont(File(font.value).readAsBytes().then(ByteData.sublistView));
      await loader.load();
    }
  });
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
  );
  final a = 'a' * 64, b = 'b' * 64;
  test(
    'Custom reaction rejects identity substitution, huge dimensions, malformed media and mutable bytes',
    () {
      final source = Uint8List.fromList(png),
          visual = ReactionVisual(
            name: 'Star',
            mime: 'image/png',
            bytes: source,
          );
      source[0] = 0;
      expect(visual.bytes, png);
      expect(() => visual.bytes[0] = 0, throwsUnsupportedError);
      final event = ChatMutation(
        id: randomId(),
        peerId: b,
        messageId: randomId(),
        messageSenderId: a,
        kind: MutationKind.reaction,
        timestamp: 10,
        emoji: visual.key,
        active: true,
        visual: visual,
      );
      expect(ChatMutation.fromJson(event.toJson()).visual!.key, visual.key);
      expect(event.withAuthor(a).visual!.bytes, png);
      expect(
        () => ChatMutation.fromJson({...event.toJson(), 'emoji': '👍'}),
        throwsFormatException,
      );
      expect(
        () => ChatMutation.fromJson({...event.toJson()}..remove('visual')),
        throwsFormatException,
      );
      final huge = Uint8List.fromList(png);
      ByteData.sublistView(huge).setUint32(16, 10000);
      expect(
        () => ReactionVisual(name: 'Bomb', mime: 'image/png', bytes: huge),
        throwsFormatException,
      );
      expect(
        () => ReactionVisual(name: 'Bad', mime: 'image/gif', bytes: png),
        throwsFormatException,
      );
    },
  );
  test(
    'Custom reactions survive message restart, idempotent replay, remove and delete',
    () {
      final store = MemoryChatStore()
        ..friends[a] = Friend(a, 'Alice', 'pinned certificate');
      final message = ChatMessage(
        id: randomId(),
        peerId: a,
        senderId: a,
        text: 'Hello',
        timestamp: 1,
      );
      store.messages.add(message);
      final controls = ChatControls(store, b),
          visual = ReactionVisual(name: 'Star', mime: 'image/png', bytes: png);
      ChatMutation event(bool active, int timestamp, MutationKind kind) =>
          ChatMutation(
            id: randomId(),
            peerId: b,
            messageId: message.id,
            messageSenderId: a,
            kind: kind,
            timestamp: timestamp,
            emoji: kind == MutationKind.reaction ? visual.key : null,
            visual: kind == MutationKind.reaction ? visual : null,
            active: kind == MutationKind.reaction ? active : null,
          );
      final add = event(true, 5, MutationKind.reaction);
      controls.apply(add, a);
      controls.apply(add, a);
      final restored = ChatMessage.fromJson(message.toJson());
      expect(restored.reactions[visual.key], {a});
      expect(restored.reactionVisuals[visual.key]!.bytes, png);
      controls.apply(event(false, 6, MutationKind.reaction), a);
      expect(message.reactionVisuals, isEmpty);
      controls.apply(add, a);
      expect(message.reactions, isEmpty);
      controls.apply(event(true, 7, MutationKind.reaction), a);
      controls.apply(event(false, 8, MutationKind.delete), a);
      expect(message.reactions, isEmpty);
      expect(message.reactionVisuals, isEmpty);
    },
  );
  test(
    'A real nested signed/encrypted custom control stays inside the mailbox wire budget',
    () async {
      final alice = DeviceIdentity.generate(), bob = DeviceIdentity.generate();
      final visual = ReactionVisual(
        name: 'Star',
        mime: 'image/png',
        bytes: png,
      );
      final event = ChatMutation(
        id: randomId(),
        peerId: bob.id,
        messageId: randomId(),
        messageSenderId: alice.id,
        kind: MutationKind.reaction,
        timestamp: 1,
        emoji: visual.key,
        visual: visual,
        active: true,
      );
      final encoded = await MailboxCrypto.seal(alice, bob.certificate, {
        'id': event.id,
        'kind': 'control',
        'control': event.toJson(includePeer: false),
      }, background: false);
      expect(encoded.length, lessThan(49152));
      expect(encoded.contains(visual.name), false);
      final opened = await MailboxCrypto.open(
        bob,
        alice.certificate,
        encoded,
        background: false,
      );
      expect(
        ChatMutation.fromJson(
          Map<String, dynamic>.from(opened['control']),
          routedPeer: bob.id,
        ).visual!.bytes,
        png,
      );
    },
  );
  test(
    'Controller deletion removes custom reactions and restores them on a failed account save',
    () async {
      final alice = DeviceIdentity.generate(), bob = DeviceIdentity.generate();
      final store = _FailingStore()
        ..friends[bob.id] = Friend(bob.id, 'Bob', bob.certificate);
      final controller = LoopController(store, alice);
      final visual = ReactionVisual(
        name: 'Star',
        mime: 'image/png',
        bytes: png,
      );
      final message = ChatMessage(
        id: randomId(),
        peerId: bob.id,
        senderId: alice.id,
        text: 'Delete me',
        timestamp: 1,
        reactions: {
          visual.key: {alice.id},
        },
        reactionVisuals: {visual.key: visual},
      );
      store.messages.add(message);
      store.fail = true;
      await expectLater(
        controller.deleteMessageForEveryone(message),
        throwsStateError,
      );
      final restored = store.messages.single;
      expect(restored.deletedAt, isNull);
      expect(restored.text, 'Delete me');
      expect(restored.reactionVisuals[visual.key]!.bytes, png);
      store.fail = false;
      await controller.deleteMessageForEveryone(restored);
      expect(store.messages.single.reactionVisuals, isEmpty);
      expect(store.messages.single.reactions, isEmpty);
      await controller.shutdown();
      controller.dispose();
    },
  );
  testWidgets(
    'Native-decoded crop and resize produces a verified compact PNG',
    (tester) async {
      final result = await tester.runAsync(
        () => createExpression([png], size: 64),
      );
      final decoded = image.decodePng(result!);
      expect(decoded!.width, 64);
      expect(decoded.height, 64);
      expect(
        ReactionVisual(
          name: 'Star',
          mime: 'image/png',
          bytes: result,
        ).bytes.length,
        lessThanOrEqualTo(16384),
      );
    },
  );
  testWidgets(
    'Animation creator keeps bounded GIF frames and supports reverse and framing',
    (tester) async {
      final first = image.Image(width: 20, height: 10),
          second = image.Image(width: 20, height: 10);
      image.fill(first, color: image.ColorRgba8(255, 0, 0, 255));
      image.fill(second, color: image.ColorRgba8(0, 0, 255, 255));
      final result = await tester.runAsync(
        () => createExpression(
          [image.encodePng(first), image.encodePng(second)],
          size: 48,
          fps: 6,
          reverse: true,
        ),
      );
      final decoded = image.decodeGif(result!);
      expect(decoded!.numFrames, 2);
      expect(decoded.width, 48);
      expect(decoded.getPixel(24, 24).b, greaterThan(200));
      expect(
        ReactionVisual(name: 'Animated', mime: 'image/gif', bytes: result).key,
        startsWith('asset:'),
      );
      await expectLater(
        createExpression([png], size: 4096),
        throwsFormatException,
      );
      await expectLater(
        createExpression(List.filled(49, png)),
        throwsFormatException,
      );
    },
  );
  testWidgets(
    'Resizing and trimming preserves slow GIF timing instead of accelerating it',
    (tester) async {
      final red = image.Image(width: 10, height: 10),
          blue = image.Image(width: 10, height: 10);
      image.fill(red, color: image.ColorRgba8(255, 0, 0, 255));
      image.fill(blue, color: image.ColorRgba8(0, 0, 255, 255));
      final encoder = image.GifEncoder()
        ..addFrame(red, duration: 50)
        ..addFrame(blue, duration: 50);
      final source = encoder.finish()!;
      final result = await tester.runAsync(
        () => createExpression([source], size: 64, end: 1),
      );
      final decoded = image.decodeGif(result!)!;
      expect(decoded.numFrames, 2);
      expect(
        decoded.frames.fold<int>(0, (sum, frame) => sum + frame.frameDuration),
        closeTo(1000, 20),
      );
    },
  );
  for (final size in [const Size(360, 740), const Size(960, 720)]) {
    testWidgets('Creator is scrollable and usable at $size with large text', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final capture = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: Brightness.dark, fontFamily: 'Segoe UI'),
          builder: (_, child) => RepaintBoundary(
            key: capture,
            child: MediaQuery(
              data: MediaQueryData(
                size: size,
                textScaler: TextScaler.linear(2),
                disableAnimations: true,
              ),
              child: child!,
            ),
          ),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: TextButton(
                onPressed: () => showExpressionCreator(ctx, png),
                child: const Text('Create'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();
      expect(find.text('Create expression'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        final boundary =
            capture.currentContext!.findRenderObject() as RenderRepaintBoundary;
        final rendered = await boundary.toImage();
        final data = await rendered.toByteData(format: ui.ImageByteFormat.png);
        rendered.dispose();
        await File(
          '../reports/v026-previews/creator-${size.width.toInt()}.png',
        ).writeAsBytes(data!.buffer.asUint8List());
      });
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets(
    'Reduced motion custom reaction is a static native frame and releases its decoder',
    (tester) async {
      final visual = ReactionVisual(
        name: 'Star',
        mime: 'image/png',
        bytes: png,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: ReactionLabel(emoji: visual.key, count: 2, visual: visual),
          ),
        ),
      );
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(find.byType(RawImage), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
