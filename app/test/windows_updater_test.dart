import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/android_release.dart';
import 'package:loopchat/core/windows_release.dart';
import 'package:loopchat/platform/windows_updater.dart';
import 'package:loopchat/platform/windows_update.dart';
import 'package:loopchat/ui/windows_update_widgets.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late RSAPrivateKey privateKey;
  late String publicXml;
  late Directory temporary;
  late WindowsUpdater updater;
  late Completer<void> applied;
  late Map<String, dynamic> manifest;
  late Map<String, dynamic> index;
  final archive = Uint8List.fromList(List.generate(4096, (i) => i % 251));
  var downloads = 0, applies = 0, saves = 0;
  var corrupt = false, offline = false, tamperedSignature = false;
  var installed = '0.2.0+18';
  Uint8List raw(Map<String, dynamic> value) =>
      Uint8List.fromList(utf8.encode(jsonEncode(value)));
  Uint8List signature(Uint8List bytes) =>
      CryptoUtils.rsaSign(privateKey, bytes);
  setUpAll(() {
    final pair = CryptoUtils.generateRSAKeyPair(keySize: 3072);
    privateKey = pair.privateKey as RSAPrivateKey;
    final public = pair.publicKey as RSAPublicKey;
    String encoded(BigInt number) {
      var hex = number.toRadixString(16);
      if (hex.length.isOdd) hex = '0$hex';
      return base64Encode(
        List.generate(
          hex.length ~/ 2,
          (i) => int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16),
        ),
      );
    }

    publicXml =
        '<RSAKeyValue><Modulus>${encoded(public.modulus!)}</Modulus><Exponent>${encoded(public.exponent!)}</Exponent></RSAKeyValue>';
  });
  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('loop-windows-update-');
    downloads = applies = saves = 0;
    applied = Completer<void>();
    corrupt = offline = tamperedSignature = false;
    installed = '0.2.0+18';
    manifest = {
      'product': 'LoopChat',
      'version': '0.25.5',
      'build': 28,
      'file': 'LoopChat-0.25.5-windows-x64.zip',
      'bytes': archive.length,
      'sha256': sha256.convert(archive).toString(),
    };
    index = {
      'product': 'LoopChatAndroid',
      'version': '0.25.5',
      'build': 28,
      'artifacts': {
        for (final abi in ['armeabi-v7a', 'arm64-v8a'])
          abi: {
            'file': 'LoopChat-0.25.5-$abi-release.apk',
            'bytes': 2048,
            'sha256': 'a' * 64,
            'versionCode': (abi == 'arm64-v8a' ? 2000 : 1000) + 28,
            'url':
                'https://github.com/$releaseRepository/releases/download/v0.25.5/LoopChat-0.25.5-$abi-release.apk',
          },
      },
    };
    updater = WindowsUpdater(
      directory: () async => temporary,
      pinnedKey: () async => publicXml,
      currentVersion: () async => installed,
      fetch: (uri, limit) async {
        if (offline) throw const SocketException('Test offline');
        final data = raw(
          uri.path.contains('android-update') ? index : manifest,
        );
        if (uri.path.endsWith('.sig')) {
          final sig = signature(data);
          if (tamperedSignature) sig[0] ^= 1;
          return Uint8List.fromList(utf8.encode(base64Encode(sig)));
        }
        return data;
      },
      download: (url, target, bytes, progress) async {
        downloads++;
        expect(safeReleaseUrl(url), isTrue);
        await target.writeAsBytes(corrupt ? [1, 2] : archive);
        progress(archive.length);
      },
      apply: (path, onReady) async {
        applies++;
        // Real helper is separately tested with native Windows processes.
        expect(await File('$path.update.json').exists(), isTrue);
        expect(await File('$path.update.json.sig').exists(), isTrue);
        await onReady();
        applied.complete();
      },
    );
  });
  tearDown(() async {
    updater.dispose();
    await temporary.delete(recursive: true);
  });

  test(
    'internet-marked updater is copied only after compiled helper/key hash verification',
    () async {
      final install = await Directory('${temporary.path}/install').create();
      final script = await File(
        '../scripts/Apply-WindowsUpdate.ps1',
      ).copy('${install.path}/Apply-WindowsUpdate.ps1');
      final key = await File(
        '../scripts/windows-update-public.xml',
      ).copy('${install.path}/windows-update-public.xml');
      if (Platform.isWindows) {
        await File(
          '${script.path}:Zone.Identifier',
        ).writeAsString('[ZoneTransfer]\r\nZoneId=3\r\n');
      }
      final staged = await stageWindowsUpdateHelper(install, temporary);
      expect(staged.path, isNot(script.path));
      expect(
        sha256.convert(await staged.readAsBytes()).toString(),
        trustedWindowsHelperSha256,
      );
      if (Platform.isWindows) {
        expect(await File('${staged.path}:Zone.Identifier').exists(), isFalse);
      }
      await script.writeAsString('untrusted code');
      await expectLater(
        stageWindowsUpdateHelper(install, temporary),
        throwsStateError,
      );
      await File('../scripts/Apply-WindowsUpdate.ps1').copy(script.path);
      await key.writeAsString('untrusted publisher key');
      await expectLater(
        stageWindowsUpdateHelper(install, temporary),
        throwsStateError,
      );
    },
  );

  test(
    'one check downloads ZIP plus signed sidecars; reuses verified cache, saves only at apply handshake',
    () async {
      await updater.check();
      expect(updater.ready, isTrue);
      expect(downloads, 1);
      expect(saves, 0);
      await updater.check();
      expect(downloads, 1);
      await updater.install(() async {
        saves++;
      });
      expect(applies, 1);
      expect(saves, 1);
    },
  );
  test(
    'bad signature, index mismatch and signed traversal never download or apply',
    () async {
      tamperedSignature = true;
      await updater.check();
      expect(updater.ready, isFalse);
      tamperedSignature = false;
      manifest['build'] = 29;
      await updater.check();
      expect(updater.ready, isFalse);
      manifest['build'] = 28;
      manifest['file'] = '../LoopChat-0.25.5-windows-x64.zip';
      await updater.check();
      expect(updater.ready, isFalse);
      expect(downloads, 0);
      expect(applies, 0);
    },
  );
  test(
    'corrupt download is removed; network recovery retries without touching unrelated files',
    () async {
      final unrelated = File('${temporary.path}/account-vault.enc');
      await unrelated.writeAsString('preserve');
      corrupt = true;
      await updater.check();
      expect(updater.ready, isFalse);
      expect(
        temporary
            .listSync()
            .whereType<File>()
            .map((f) => f.path)
            .where((p) => p.endsWith('.part')),
        isEmpty,
      );
      offline = true;
      await updater.check();
      expect(updater.ready, isFalse);
      corrupt = offline = false;
      await updater.check();
      expect(updater.ready, isTrue);
      expect(await unrelated.readAsString(), 'preserve');
    },
  );
  test(
    'cached ZIP or manifest tampering blocks install without calling save/exit',
    () async {
      await updater.check();
      await updater.readyFile!.writeAsBytes([1, 2]);
      await updater.install(() async {
        saves++;
      });
      expect(applies, 0);
      expect(saves, 0);
      await updater.check();
      await File('${updater.readyFile!.path}.update.json').writeAsString('{}');
      await updater.install(() async {
        saves++;
      });
      expect(applies, 0);
      expect(saves, 0);
    },
  );
  test(
    'same/older stable version never downloads or downgrades development build',
    () async {
      for (installed in ['0.25.5+28', '0.26.0-dev.1+29', '0.27.0+30']) {
        await updater.check();
        expect(updater.ready, isFalse);
      }
      expect(downloads, 0);
      final release = WindowsRelease.verify(
        raw(manifest),
        signature(raw(manifest)),
        publicXml,
      );
      expect(release.newerThan('0.25.5-dev.1+27'), isTrue);
      expect(() => release.newerThan('unrecognized'), throwsFormatException);
    },
  );
  testWidgets(
    'desktop update dialog offers check and restart without a file picker',
    (tester) async {
      await tester.runAsync(updater.check);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: WindowsUpdatesDialog(
              updater: updater,
              saveAndExit: () async {
                saves++;
              },
              importArchive: () async {},
            ),
          ),
        ),
      );
      expect(find.text('Check now'), findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(find.text('Update & restart'));
        await applied.future.timeout(const Duration(seconds: 10));
      });
      await tester.pump();
      expect(applies, 1);
      expect(saves, 1);
    },
  );
}
