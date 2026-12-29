import 'support/fonts.dart';
import 'package:loopchat/ui/reaction_picker.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/social.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/usage_agreement.dart';
import 'package:loopchat/ui/loopchat_app.dart';

void main() {
  late DeviceIdentity identity;
  setUpAll(() => identity = DeviceIdentity.generate());
  for (final size in [const Size(1280, 720), const Size(360, 640)]) {
    testWidgets(
      'SIMULATED V0.22.0 compact rows and lazy 1000-message history at $size',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.runAsync(() async {
          // Local font loading is only for readable test previews. System fonts
          // are never copied into the distributed application or source ZIP.
          for (final entry in {
            'Segoe UI': uiFont,
            'Segoe UI Emoji': Platform.isWindows ? 'C:/Windows/Fonts/seguiemj.ttf' : uiFont,
            'MaterialIcons':
                iconsFont,
          }.entries) {
            final font = File(entry.value);
            if (!await font.exists()) continue;
            final bytes = await font.readAsBytes();
            final loader = FontLoader(entry.key)
              ..addFont(Future.value(ByteData.sublistView(bytes)));
            await loader.load();
          }
        });
        final store = MemoryChatStore()
          ..agreementVersion = usageAgreementVersion
          ..agreementAcceptedAt = 1;
        final peer = 'b' * 64;
        store.friends[peer] = Friend(peer, 'ExampleUser', identity.certificate);
        store.social.permissions[peer] = DmPermission.accepted;
        store.social.readOrder[peer] = 1000; // Existing history already read.
        store.social.notificationPromptDismissed = true;
        store.social.drafts[peer] = 'What time are we meeting tomorrow?';
        for (var index = 0; index < 1000; index++) {
          final mine = index % 6 >= 3;
          store.messages.add(
            ChatMessage(
              id: randomId(),
              peerId: peer,
              senderId: mine ? identity.id : peer,
              text: index == 999
                  ? 'Photos can wait. Your message is already saved.'
                  : index == 998
                  ? 'I’ll read it when I get back.'
                  : 'Demo message $index',
              timestamp:
                  DateTime(2026, 10, 12, 18).millisecondsSinceEpoch +
                  index * 1000,
              timelineOrder: index + 1,
              delivery: Delivery.delivered,
              reactions: index == 999
                  ? {
                      '🔥': {identity.id, peer},
                    }
                  : null,
            ),
          );
        }
        final controller = LoopController(store, identity);
        final boundaryKey = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundaryKey,
            child: LoopChatApp(controller: controller),
          ),
        );
        await tester.pumpAndSettle();
        final clock = Stopwatch()..start();
        await tester.tap(find.text('ExampleUser').first);
        await tester.pumpAndSettle();
        clock.stop();
        expect(
          find.text('Photos can wait. Your message is already saved.'),
          findsOneWidget,
        );
        expect(
          find.byWidgetPredicate(
            (w) => w is ReactionLabel && w.emoji == '🔥' && w.count == 2,
          ),
          findsOneWidget,
        );
        final composer = tester.widget<TextField>(find.byType(TextField).last);
        expect(composer.controller!.text, 'What time are we meeting tomorrow?');
        final rendered = find
            .byWidgetPredicate(
              (widget) =>
                  widget.key is ValueKey<String> &&
                  (widget.key as ValueKey<String>).value.startsWith(
                    'message-content:',
                  ),
            )
            .evaluate()
            .length;
        expect(rendered, greaterThan(0));
        expect(
          rendered,
          lessThan(80),
          reason: 'The history must render lazily',
        );
        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('squareSend')), findsOneWidget);
        expect(tester.getSize(find.byKey(const Key('squareSend'))).width, 42);
        expect(find.textContaining('Text queues online'), findsNothing);
        if (size.width < 600) {
          final width = tester.getSize(find.byType(TextField).last).width;
          expect(
            width,
            greaterThan(120),
            reason: 'Composer text must retain usable width',
          );
          expect(find.byTooltip('Emoji & GIFs'), findsOneWidget);
          expect(find.byTooltip('Voice message'), findsOneWidget);
          await tester.tap(find.byTooltip('Add attachments'));
          await tester.pumpAndSettle();
          expect(find.text('Attach files or videos'), findsOneWidget);
          expect(find.text('Attach photos'), findsOneWidget);
          expect(find.text('Take a photo'), findsOneWidget);
          Navigator.of(tester.element(find.text('Take a photo'))).pop();
          await tester.pumpAndSettle();
        }
        await tester.runAsync(() async {
          final output = Directory('../reports/v022-previews');
          await output.create(recursive: true);
          final boundary =
              boundaryKey.currentContext!.findRenderObject()
                  as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 1);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await File(
            '${output.path}/chat-${size.width.toInt()}.png',
          ).writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
          await File(
            '${output.path}/history-${size.width.toInt()}.json',
          ).writeAsString(
            jsonEncode({
              'kind':
                  'Flutter widget test with synthetic messages; no radio or tablet measurement',
              'historyRows': 1000,
              'renderedMessageTexts': rendered,
              'openAndPumpMilliseconds': clock.elapsedMilliseconds,
              'viewport': '${size.width.toInt()}x${size.height.toInt()}',
            }),
          );
        });
        if (size.width > 800) {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('quickSwitcherSearch')), findsOneWidget);
          await tester.enterText(
            find.byKey(const Key('quickSwitcherSearch')),
            'exampleuser',
          );
          await tester.testTextInput.receiveAction(TextInputAction.done);
          await tester.pumpAndSettle();
          expect(
            find.text('What time are we meeting tomorrow?'),
            findsOneWidget,
          );
        }
        await tester.longPress(
          find.text('Photos can wait. Your message is already saved.'),
        );
        await tester.pumpAndSettle();
        expect(find.text('Edit message'), findsOneWidget);
        expect(find.text('Delete for everyone'), findsOneWidget);
        expect(find.text('Pin message'), findsOneWidget);
        expect(tester.takeException(), isNull);
        Navigator.of(tester.element(find.text('Edit message'))).pop();
        await tester.pumpAndSettle();
        store.friends.remove(peer);
        controller.notifyListeners();
        await tester.pumpAndSettle();
        expect(
          find.text('This conversation is no longer available.'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(controller.shutdown);
        controller.dispose();
      },
    );
  }
}
