import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/platform/windows_updater.dart';

void main() {
  test(
    'LIVE public Windows update downloads and verifies all signed files without installing',
    () async {
      final temporary = await Directory.systemTemp.createTemp(
        'loop-live-windows-update-',
      );
      final updater = WindowsUpdater(
        directory: () async => temporary,
        currentVersion: () async => '0.2.0+18',
        pinnedKey: () => File('assets/update-public.xml').readAsString(),
        apply: (_, _) async =>
            fail('Public download verification must never install'),
      );
      try {
        await updater.check();
        expect(updater.ready, isTrue, reason: updater.status);
        expect(
          await File('${updater.readyFile!.path}.update.json').exists(),
          isTrue,
        );
        expect(
          await File('${updater.readyFile!.path}.update.json.sig').exists(),
          isTrue,
        );
        await File('../reports/v026-windows-public-update.json').writeAsString(
          const JsonEncoder.withIndent('  ').convert({
            'passed': true,
            'kind':
                'Actual HTTPS download using WindowsUpdater and pinned publisher verification',
            'version': updater.release!.version,
            'build': updater.release!.build,
            'bytes': await updater.readyFile!.length(),
            'sha256': updater.release!.sha256,
            'sidecarsDownloadedTogether': true,
            'installed': false,
          }),
        );
      } finally {
        updater.dispose();
        await temporary.delete(recursive: true);
      }
    },
    skip: Platform.environment['LOOPCHAT_LIVE_UPDATE_TEST'] != '1',
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
