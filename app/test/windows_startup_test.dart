import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/ui/windows_startup_tile.dart';

void main() {
  testWidgets(
    'Startup is opt-in, persists through OS API, preserves state on failure and can be disabled without alerts',
    (tester) async {
      var enabled = false, fail = false;
      final changes = <bool>[];
      final binding =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      binding.setMockMethodCallHandler(WindowsStartupTile.channel, (
        call,
      ) async {
        if (call.method == 'startup') return enabled;
        if (call.method == 'setStartup') {
          if (fail) throw PlatformException(code: 'denied');
          enabled = call.arguments as bool;
          changes.add(enabled);
        }
        return null;
      });
      addTearDown(
        () =>
            binding.setMockMethodCallHandler(WindowsStartupTile.channel, null),
      );
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: WindowsStartupTile(notificationsEnabled: true)),
        ),
      );
      await tester.pumpAndSettle();
      expect(changes, isEmpty);
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(changes, [true]);
      fail = true;
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        true,
      );
      expect(
        find.text('Windows could not save this setting. Try again.'),
        findsOneWidget,
      );
      fail = false;
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: WindowsStartupTile(notificationsEnabled: false)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(changes, [true, false]);
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).onChanged,
        isNull,
      );
    },
  );
}
