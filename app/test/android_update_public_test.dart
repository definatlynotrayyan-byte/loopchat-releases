import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/platform/android_update.dart';

/// Only device metadata is simulated. HTTPS, signature verification, APK
/// download, checksum verification and cache handling use the actual updater.
class _Device implements AndroidUpdateBridge {
  final String abi;
  _Device(this.abi);
  @override
  Future<Map<String, dynamic>> info() async => {
    'abi': abi,
    'versionCode': (abi == 'arm64-v8a' ? 2000 : 1000) + 28,
  };
  @override
  Future<bool> install(String path) async =>
      throw StateError('Public verification must never install an app.');
}

void main() {
  test(
    'LIVE installed-app update feed selects and verifies both Android APKs',
    () async {
      final temporary = await Directory.systemTemp.createTemp(
        'loop-live-android-update-',
      );
      final results = <Map<String, dynamic>>[];
      try {
        for (final abi in ['armeabi-v7a', 'arm64-v8a']) {
          var downloads = 0;
          final updater = AndroidUpdater(
            bridge: _Device(abi),
            directory: () async => Directory('${temporary.path}/$abi'),
            pinnedKey: () => File('assets/update-public.xml').readAsString(),
            download: (uri, file, bytes, progress) async {
              downloads++;
              await AndroidUpdater.downloadArtifact(uri, file, bytes, progress);
            },
          );
          try {
            await updater.check(manual: true);
            expect(updater.ready, isTrue, reason: updater.status);
            final expected = Platform.environment['LOOPCHAT_EXPECTED_UPDATE'];
            if (expected != null) expect(updater.release!.version, expected);
            final artifact = updater.release!.artifacts[abi]!;
            expect(updater.readyFile!.uri.pathSegments.last, artifact.file);
            expect(await updater.readyFile!.length(), artifact.bytes);
            expect(downloads, 1);
            // Rechecking must validate/reuse the same APK, not download again.
            await updater.check(manual: true);
            expect(updater.ready, isTrue, reason: updater.status);
            expect(downloads, 1);
            results.add({
              'abi': abi,
              'version': updater.release!.version,
              'build': updater.release!.build,
              'bytes': artifact.bytes,
              'sha256': artifact.sha256,
              'signedDownloadAndCacheReuseVerified': true,
              'installationAttempted': false,
            });
          } finally {
            updater.dispose();
          }
        }
        await File('../reports/v026-android-public-update.json').writeAsString(
          const JsonEncoder.withIndent('  ').convert({
            'passed': true,
            'kind':
                'Real HTTPS updater with simulated Android device metadata; '
                'not a physical-device installation test',
            'artifacts': results,
          }),
        );
      } finally {
        await temporary.delete(recursive: true);
      }
    },
    skip: Platform.environment['LOOPCHAT_LIVE_UPDATE_TEST'] != '1',
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
