import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/android_release.dart';
import 'package:loopchat/platform/android_update.dart';
import 'package:loopchat/ui/android_update_widgets.dart';

class Bridge implements AndroidUpdateBridge {
  int code = 2011, installs = 0;
  bool permission = true;
  final events = <String>[];
  @override
  Future<Map<String, dynamic>> info() async => {
    'versionCode': code,
    'abi': 'arm64-v8a',
    'version': code >= 2012 ? '0.0.10' : '0.0.9',
  };
  @override
  Future<bool> install(String path) async {
    events.add('install');
    installs++;
    return permission;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late RSAPrivateKey privateKey;
  late String publicXml;
  final apk = Uint8List.fromList(
    List.generate(2048, (i) => i % 256),
  ); // Fake APK for transport tests only.
  late Map<String, dynamic> manifest;
  late Directory temporary;
  late Bridge bridge;
  late AndroidUpdater updater;
  int downloads = 0;
  bool badDownload = false, offline = false;
  Uint8List raw() => Uint8List.fromList(utf8.encode(jsonEncode(manifest)));
  Uint8List sign(Uint8List data) => CryptoUtils.rsaSign(privateKey, data);
  setUpAll(() {
    final pair = CryptoUtils.generateRSAKeyPair(keySize: 3072);
    privateKey = pair.privateKey as RSAPrivateKey;
    final public = pair.publicKey as RSAPublicKey;
    String encoded(BigInt value) {
      var hex = value.toRadixString(16);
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
    manifest = {
      'product': 'LoopChatAndroid',
      'version': '0.0.10',
      'build': 12,
      'artifacts': {
        for (final abi in ['armeabi-v7a', 'arm64-v8a'])
          abi: {
            'file': 'LoopChat-0.0.10-$abi-release.apk',
            'bytes': apk.length,
            'sha256': sha256.convert(apk).toString(),
            'versionCode': (abi == 'arm64-v8a' ? 2000 : 1000) + 12,
            'url':
                'https://github.com/$releaseRepository/releases/download/v0.0.10/LoopChat-0.0.10-$abi-release.apk',
          },
      },
    };
    temporary = await Directory.systemTemp.createTemp('loopchat-updater-test-');
    bridge = Bridge();
    downloads = 0;
    badDownload = false;
    offline = false;
    updater = AndroidUpdater(
      bridge: bridge,
      directory: () async => temporary,
      pinnedKey: () async => publicXml,
      fetch: (uri, limit) async {
        if (offline) throw const SocketException('Test offline');
        final data = raw();
        return uri.path.endsWith('.sig')
            ? Uint8List.fromList(utf8.encode(base64Encode(sign(data))))
            : data;
      },
      download: (uri, file, bytes, progress) async {
        downloads++;
        await file.writeAsBytes(badDownload ? [1, 2, 3] : apk);
        progress(apk.length);
      },
    );
  });
  tearDown(() async {
    updater.dispose();
    await temporary.delete(recursive: true);
  });
  test('RSA signed manifest verifies; tampered bytes and signature fail', () {
    final data = raw(), signature = sign(raw());
    expect(
      AndroidRelease.verify(
        data,
        signature,
        publicXml,
      ).artifacts['arm64-v8a']!.versionCode,
      2012,
    );
    data[data.length - 2] ^= 1;
    expect(
      () => AndroidRelease.verify(data, signature, publicXml),
      throwsA(isA<FormatException>()),
    );
    signature[0] ^= 1;
    expect(
      () => AndroidRelease.verify(raw(), signature, publicXml),
      throwsA(isA<FormatException>()),
    );
  });
  test('signed wrong host, traversal, metadata and ABI are rejected', () {
    final artifact = manifest['artifacts']['arm64-v8a'] as Map;
    for (final url in [
      'https://127.0.0.1/a.apk',
      'http://github.com/$releaseRepository/releases/download/v0.0.10/LoopChat-0.0.10-arm64-v8a-release.apk',
      'https://github.com/$releaseRepository/releases/download/v0.0.10/../LoopChat-0.0.10-arm64-v8a-release.apk',
    ]) {
      artifact['url'] = url;
      expect(
        () => AndroidRelease.verify(raw(), sign(raw()), publicXml),
        throwsA(isA<FormatException>()),
      );
    }
    artifact['url'] =
        'https://github.com/$releaseRepository/releases/download/v0.0.10/LoopChat-0.0.10-arm64-v8a-release.apk';
    artifact['bytes'] = 65 * 1024 * 1024;
    expect(
      () => AndroidRelease.verify(raw(), sign(raw()), publicXml),
      throwsA(isA<FormatException>()),
    );
    artifact['bytes'] = apk.length;
    manifest['artifacts'] = {'x86_64': artifact};
    expect(
      () => AndroidRelease.verify(raw(), sign(raw()), publicXml),
      throwsA(isA<FormatException>()),
    );
    expect(
      AndroidUpdater.allowedDownloadHost(
        Uri.parse('https://github.com.evil.test/a'),
      ),
      isFalse,
    );
    expect(
      AndroidUpdater.allowedDownloadHost(
        Uri.parse('https://user@github.com/a'),
      ),
      isFalse,
    );
  });
  test('download and cache verify; data saves before install', () async {
    await updater.check();
    expect(updater.ready, isTrue);
    expect(downloads, 1);
    await updater.check();
    expect(downloads, 1);
    await updater.install(() async {
      bridge.events.add('save');
    });
    expect(bridge.events, ['save', 'install']);
    expect(bridge.installs, 1);
  });
  test('up to date and downgrade do not download or install', () async {
    for (final code in [2012, 2013]) {
      bridge.code = code;
      await updater.check();
      expect(updater.ready, isFalse);
      expect(downloads, 0);
      await updater.install(
        () async => fail('Must not save for rejected update'),
      );
    }
    expect(bridge.installs, 0);
  });
  test(
    'Cancelled installer retains downloaded update and reports actual installed version',
    () async {
      await updater.check();
      await updater.install(() async {});
      updater.resumed();
      await Future<void>.delayed(Duration.zero);
      expect(updater.ready, true);
      expect(updater.installedVersion, '0.0.9');
      expect(updater.status, contains('not completed'));
      expect(downloads, 1);
    },
  );
  test(
    'Returning after successful install clears stale Update controls',
    () async {
      await updater.check();
      await updater.install(() async {});
      bridge.code = 2012;
      updater.resumed();
      await Future<void>.delayed(Duration.zero);
      expect(updater.ready, false);
      expect(updater.installedVersion, '0.0.10');
      expect(updater.status, contains('is installed'));
      await updater.check();
      expect(updater.ready, false);
      expect(bridge.installs, 1);
      expect(downloads, 1);
    },
  );
  test(
    'truncated download cleans partial file and never becomes ready',
    () async {
      badDownload = true;
      await updater.check(manual: true);
      expect(updater.ready, isFalse);
      expect(await temporary.list().toList(), isEmpty);
      expect(updater.busy, isFalse);
    },
  );
  test('cache tampering blocks install; subsequent check repairs it', () async {
    await updater.check();
    await updater.readyFile!.writeAsBytes(List.filled(apk.length, 9));
    await updater.install(() async => fail('Must not save for changed APK'));
    expect(bridge.installs, 0);
    expect(updater.ready, isFalse);
    await updater.check();
    expect(updater.ready, isTrue);
    expect(downloads, 2);
  });
  test(
    'offline retains verified update and permission flow can retry',
    () async {
      await updater.check();
      offline = true;
      await updater.check();
      expect(updater.ready, isTrue);
      bridge.permission = false;
      await updater.install(() async {});
      expect(updater.needsPermission, isTrue);
      bridge.permission = true;
      await updater.install(() async {});
      expect(updater.needsPermission, isFalse);
      expect(bridge.installs, 2);
    },
  );
  test('concurrent checks use one download', () async {
    await Future.wait([updater.check(), updater.check()]);
    expect(downloads, 1);
    expect(updater.ready, isTrue);
  });
  testWidgets('update controls fit a small phone and landscape layout', (
    tester,
  ) async {
    await tester.runAsync(() => updater.check());
    for (final size in [const Size(360, 640), const Size(667, 375)]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            bottomNavigationBar: AndroidUpdateBar(
              updater: updater,
              saveData: () async {},
            ),
            body: AndroidUpdatesDialog(updater: updater, saveData: () async {}),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Update'), findsNWidgets(2));
    }
    await tester.pumpWidget(const SizedBox.shrink());
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}
