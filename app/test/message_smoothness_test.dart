import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/usage_agreement.dart';
import 'package:loopchat/ui/loopchat_app.dart';
import 'package:loopchat/ui/message_row.dart';
import 'package:loopchat/ui/message_text.dart';

void main() {
  testWidgets(
    'arrival retains visible message state and lazily mounts long history',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final identity = DeviceIdentity.generate(), peer = 'b' * 64;
      final store = MemoryChatStore()
        ..agreementVersion = usageAgreementVersion
        ..agreementAcceptedAt = 1;
      store.social.notificationPromptDismissed = true;
      store.friends[peer] = Friend(peer, 'Maya', identity.certificate);
      ChatMessage row(int order) => ChatMessage(
        id: 'row-$order',
        peerId: peer,
        senderId: peer,
        text: 'Retained message $order',
        timestamp: order * 1000,
        timelineOrder: order,
      );
      store.messages.addAll([for (var i = 1; i <= 1000; i++) row(i)]);
      store.social.readOrder[peer] = 1000;
      final controller = LoopController(store, identity);
      await tester.pumpWidget(
        LoopChatApp(controller: controller, initialConversation: peer),
      );
      await tester.pumpAndSettle();
      final key = ValueKey('history:$peer:row-1000');
      final existing = find.byKey(key);
      expect(existing, findsOneWidget);
      final text = find.descendant(
        of: existing,
        matching: find.byType(MessageText),
      );
      final state = tester.state(text);
      for (var i = 1001; i <= 1003; i++) {
        store.messages.add(row(i));
        controller.notifyListeners();
        await tester.pumpAndSettle();
      }
      expect(
        tester.state(
          find.descendant(
            of: find.byKey(key),
            matching: find.byType(MessageText),
          ),
        ),
        same(state),
      );
      expect(find.byType(ChatMessageRow).evaluate().length, lessThan(50));
      expect(
        find.descendant(
          of: find.byKey(ValueKey('history:$peer:row-1003')),
          matching: find.text('Retained message 1003'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(controller.shutdown);
      controller.dispose();
    },
  );
}
