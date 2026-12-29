import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/ui/message_row.dart';

void main() {
  testWidgets(
    'Actual input gestures: mouse hold does not open actions; right click, touch and stylus do',
    (tester) async {
      var opened = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: MessageContextActions(
                onMenu: () => opened++,
                child: const SizedBox(
                  width: 300,
                  height: 80,
                  child: Text('Message target'),
                ),
              ),
            ),
          ),
        ),
      );
      final target = tester.getCenter(find.text('Message target'));
      final mouse = await tester.startGesture(
        target,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump(const Duration(milliseconds: 900));
      expect(opened, 0);
      await mouse.up();
      expect(opened, 0);
      final rightClick = await tester.startGesture(
        target,
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await rightClick.up();
      await tester.pump();
      expect(opened, 1);
      await tester.longPress(find.text('Message target'));
      expect(
        opened,
        2,
        reason: 'Touch hold works even at a desktop-sized viewport',
      );
      final pen = await tester.startGesture(
        target,
        kind: PointerDeviceKind.stylus,
      );
      await tester.pump(const Duration(milliseconds: 900));
      await pen.up();
      expect(opened, 3);
      expect(tester.takeException(), isNull);
    },
  );
}
