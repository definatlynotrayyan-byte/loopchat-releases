import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/platform/windows_shortcut.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'SIMULATED Windows shell: creates once, preserves user deletion, retries failures and explicit recreation',
    () async {
      final temporary = await Directory.systemTemp.createTemp(
        'loopchat-shortcut-',
      );
      var calls = 0, fail = false;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(WindowsDesktopShortcut.channel, (
        call,
      ) async {
        expect(
          call.method,
          isIn(['ensureDesktopShortcut', 'repairDesktopShortcut']),
        );
        calls++;
        if (fail) throw PlatformException(code: 'shortcut');
        return true;
      });
      try {
        final service = WindowsDesktopShortcut(
          support: () async => Directory('${temporary.path}/support'),
        );
        fail = true;
        await expectLater(service.ensure(), throwsA(isA<PlatformException>()));
        fail = false;
        await service.ensure();
        expect(calls, 2);
        await service.ensure();
        expect(calls, 2);
        await service.ensure(requested: true);
        expect(calls, 3);
        final relocated = WindowsDesktopShortcut(
          support: () async => Directory('${temporary.path}/support'),
          executable: 'C:\\Apps\\new-loopchat\\loopchat.exe',
        );
        await relocated.ensure();
        expect(calls, 4);
        await relocated.ensure();
        expect(calls, 4);
      } finally {
        messenger.setMockMethodCallHandler(
          WindowsDesktopShortcut.channel,
          null,
        );
        await temporary.delete(recursive: true);
      }
    },
    skip: !Platform.isWindows,
  );
}
