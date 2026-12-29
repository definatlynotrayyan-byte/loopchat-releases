import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/usage_agreement.dart';
import 'package:loopchat/platform/clipboard_sharing.dart';
import 'package:loopchat/ui/loopchat_app.dart';

void main() {
  testWidgets(
    'SIMULATED native clipboard / actual Ctrl+V: screenshot stages with caption intact and no upload',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var reads = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(ClipboardSharing.channel, (call) async {
            if (call.method == 'readAttachments') {
              reads++;
              return {
                'png': base64Decode(
                  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
                ),
              };
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(ClipboardSharing.channel, null),
      );
      final identity = DeviceIdentity.generate(),
          peer = DeviceIdentity.generate(),
          store = MemoryChatStore()
            ..agreementVersion = usageAgreementVersion
            ..agreementAcceptedAt = 1;
      store.friends[peer.id] = Friend(peer.id, 'Test friend', peer.certificate);
      final controller = LoopController(store, identity);
      await tester.pumpWidget(
        LoopChatApp(controller: controller, initialConversation: peer.id),
      );
      await tester.pumpAndSettle();
      expect(reads, 0);
      final field = find.byType(TextField).last;
      await tester.enterText(field, 'Keep this caption');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();
      expect(reads, 1);
      expect(find.text('Screenshot.png'), findsOneWidget);
      expect(
        tester.widget<TextField>(field).controller!.text,
        'Keep this caption',
      );
      expect(store.messages, isEmpty);
      await tester.tap(find.byTooltip('Remove Screenshot.png'));
      await tester.pumpAndSettle();
      expect(find.text('Screenshot.png'), findsNothing);
      expect(
        tester.widget<TextField>(field).controller!.text,
        'Keep this caption',
      );
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => controller.shutdown());
      controller.dispose();
    },
  );
}
