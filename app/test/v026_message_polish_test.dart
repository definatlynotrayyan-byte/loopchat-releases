import 'support/fonts.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:crypto/crypto.dart' as hash;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/file_attachment.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/profile.dart';
import 'package:loopchat/core/social.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/usage_agreement.dart';
import 'package:loopchat/platform/gif_catalog.dart';
import 'package:loopchat/ui/chat_media.dart';
import 'package:loopchat/ui/create_group_form.dart';
import 'package:loopchat/ui/emoji_gif_picker.dart';
import 'package:loopchat/ui/file_image_preview.dart';
import 'package:loopchat/ui/gif_picker.dart';
import 'package:loopchat/ui/loopchat_app.dart';
import 'package:loopchat/ui/message_row.dart';
import 'package:loopchat/ui/poll_editor.dart';
import 'gif_test.dart' show bookmark, result;

class _Controller extends LoopController {
  final Uint8List photo;
  _Controller(super.store, super.identity, this.photo);
  @override
  Future<Uint8List> imageFilePreview(
    FileAttachment file,
    bool Function() active,
  ) async => photo;
}

Future<void> _decode(WidgetTester tester) async {
  for (var n = 0; n < 16; n++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 35)),
    );
    await tester.pump();
  }
  await tester.pump(const Duration(milliseconds: 200));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DeviceIdentity identity;
  late Uint8List portrait, landscape;
  setUpAll(() async {
    identity = DeviceIdentity.generate();
    final canvas = image.Image(width: 160, height: 320);
    image.fill(canvas, color: image.ColorRgb8(39, 107, 97));
    image.fillRect(
      canvas,
      x1: 10,
      y1: 10,
      x2: 150,
      y2: 150,
      color: image.ColorRgb8(132, 201, 182),
    );
    image.fillCircle(
      canvas,
      x: 80,
      y: 230,
      radius: 50,
      color: image.ColorRgb8(225, 187, 120),
    );
    portrait = Uint8List.fromList(image.encodePng(canvas));
    landscape = Uint8List.fromList(
      image.encodeGif(image.copyRotate(canvas, angle: 90)),
    );
    for (final font in {
      'Segoe UI': uiFont,
      'MaterialIcons':
          iconsFont,
    }.entries) {
      if (!await File(font.value).exists()) continue;
      await (FontLoader(
            font.key,
          )..addFont(File(font.value).readAsBytes().then(ByteData.sublistView)))
          .load();
    }
  });

  testWidgets(
    'Real chat photos and files align beneath authors at laptop and phone widths',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      for (final width in [1280.0, 360.0]) {
        for (final mine in [true, false]) {
          tester.view.physicalSize = Size(width, 900);
          tester.view.devicePixelRatio = 1;
          final peer = 'b' * 64;
          final store = MemoryChatStore()
            ..profileName = 'Alex'
            ..agreementVersion = usageAgreementVersion
            ..agreementAcceptedAt = 1;
          store.social.notificationPromptDismissed = true;
          store.friends[peer] = Friend(peer, 'Maya', identity.certificate);
          store.social.permissions[peer] = DmPermission.accepted;
          final record = ChatMessage(
            id: randomId(),
            peerId: peer,
            senderId: mine ? identity.id : peer,
            text: 'A photo from today',
            timestamp: DateTime(2026, 10, 20, 9, 39).millisecondsSinceEpoch,
            delivery: Delivery.delivered,
            timelineOrder: 1,
            media: MediaAsset('Portrait.png', portrait),
          );
          store.messages.add(record);
          final controller = _Controller(store, identity, portrait);
          final boundaryKey = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundaryKey,
              child: LoopChatApp(controller: controller),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Maya').first);
          await _decode(tester);
          final row = find.byType(ChatMessageRow);
          final author = find.descendant(
            of: row,
            matching: find.text(mine ? 'Alex' : 'Maya'),
          );
          final text = find.text('A photo from today');
          final media = find.byType(ChatMedia);
          expect(media, findsOneWidget);
          final anchor = tester.getTopLeft(text).dx;
          expect(tester.getTopLeft(media).dx, closeTo(anchor, .1));
          expect(tester.getTopLeft(author).dx, closeTo(anchor, .1));
          final box = tester.getSize(media);
          expect(box.width / box.height, closeTo(.5, .01));
          expect(box.height, lessThanOrEqualTo(480));
          expect(find.byTooltip('Emoji & GIFs'), findsOneWidget);
          expect(find.byTooltip('Voice message'), findsOneWidget);
          expect(tester.takeException(), isNull);

          if (width == 1280 && !mine) {
            await tester.runAsync(() async {
              final boundary =
                  boundaryKey.currentContext!.findRenderObject()
                      as RenderRepaintBoundary;
              final preview = await boundary.toImage();
              final png = await preview.toByteData(
                format: ui.ImageByteFormat.png,
              );
              await File(
                '../reports/v026-left-aligned-media.png',
              ).writeAsBytes(png!.buffer.asUint8List());
              preview.dispose();
            });
          }

          // The same real message row also displays large/file-backed photos.
          final file = FileAttachment(
            id: randomId(),
            name: 'Photo.PNG',
            bytes: portrait.length,
            sha256: hash.sha256.convert(portrait).toString(),
            key: base64Encode(randomBytes(32)),
            nonce: base64Encode(randomBytes(8)),
          );
          store.messages.add(
            ChatMessage(
              id: randomId(),
              peerId: peer,
              senderId: record.senderId,
              text: 'File-backed photo',
              timestamp: record.timestamp + 1000,
              delivery: Delivery.delivered,
              timelineOrder: 2,
              file: file,
            ),
          );
          controller.notifyListeners();
          await _decode(tester);
          expect(find.byType(FileImagePreview), findsOneWidget);
          final raw = find.descendant(
            of: find.byType(FileImagePreview),
            matching: find.byType(RawImage),
          );
          expect(raw, findsOneWidget);
          expect(tester.getTopLeft(raw).dx, closeTo(anchor, .1));
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
          await tester.runAsync(controller.shutdown);
          controller.dispose();
        }
      }
    },
  );

  testWidgets(
    'Online GIF natural aspect and left edge match message text after loading',
    (tester) async {
      final catalog = GifCatalog(
        proxy: 'https://relay.example.org',
        fetch: (uri, limit) async => uri.host == 'relay.example.org'
            ? Uint8List.fromList(
                utf8.encode(
                  jsonEncode({
                    'results': [result()],
                    'next': '',
                  }),
                ),
              )
            : landscape,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 800,
              child: ChatMessageRow(
                avatar: const CircleAvatar(child: Text('M')),
                name: 'Maya',
                time: '9:39 AM',
                nameColor: Colors.teal,
                grouped: false,
                mine: false,
                openProfile: () {},
                reply: () {},
                react: () {},
                menu: () {},
                content: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Here is the GIF'),
                    RemoteGifPreview(
                      catalog: catalog,
                      bookmark: bookmark,
                      chatLayout: true,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await _decode(tester);
      expect(find.byType(ChatMedia), findsOneWidget);
      final media = find.byType(ChatMedia);
      expect(
        tester.getTopLeft(media).dx,
        closeTo(tester.getTopLeft(find.text('Here is the GIF')).dx, .1),
      );
      final size = tester.getSize(media);
      expect(size.width / size.height, closeTo(2, .01));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('Group and poll errors stay directly under the relevant field', (
    tester,
  ) async {
    final controller = _Controller(MemoryChatStore(), identity, portrait);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CreateGroupForm(
            controller: controller,
            onCreated: () => fail('Empty group must not be created'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Create group'));
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.decoration!.errorText, 'Oops, you forgot to name your group.');
    expect(find.byType(SnackBar), findsNothing);
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: PollEditor())),
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Create poll'));
    await tester.pumpAndSettle();
    final fields = tester
        .widgetList<TextField>(find.byType(TextField))
        .toList();
    expect(
      fields.first.decoration!.errorText,
      'Oops, what would you like to ask?',
    );
    expect(fields[1].decoration!.errorText, 'Add an answer here.');
    expect(fields[2].decoration!.errorText, 'Add an answer here.');
    expect(find.byType(SnackBar), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(controller.shutdown);
    controller.dispose();
  });

  testWidgets('Emoji tab never requests online GIFs until its GIF tab opens', (
    tester,
  ) async {
    final controller = _Controller(MemoryChatStore(), identity, portrait);
    var requests = 0;
    final catalog = GifCatalog(
      proxy: 'https://relay.example.org',
      fetch: (uri, limit) async {
        requests++;
        return Uint8List.fromList(utf8.encode('{"results":[],"next":""}'));
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: EmojiGifPicker(controller: controller, catalog: catalog),
      ),
    );
    await tester.pumpAndSettle();
    expect(requests, 0);
    expect(find.byType(GifPicker), findsNothing);
    await tester.tap(find.text('GIFs').first);
    await tester.pumpAndSettle();
    expect(find.byType(GifPicker), findsOneWidget);
    expect(requests, greaterThan(0));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(controller.shutdown);
    controller.dispose();
  });
}
