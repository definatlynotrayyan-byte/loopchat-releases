import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/file_attachment.dart';
import 'package:loopchat/core/profile.dart';
import 'package:loopchat/core/remote_banner.dart';
import 'package:loopchat/platform/banner_storage.dart';
import 'package:loopchat/platform/online_directory.dart';
import 'package:loopchat/ui/profile_widgets.dart';

class _BannerDirectory extends OnlineDirectory {
  final chunks = <int, String>{};
  int bytes = 0, gets = 0;
  String? asset;
  bool complete = false, active = false;
  _BannerDirectory(DeviceIdentity identity)
    : super(identity, 'wss://test.example');
  @override
  Future<Map<String, dynamic>> call(
    String action,
    Map<String, dynamic> data,
  ) async {
    switch (action) {
      case 'banner-open':
        bytes = data['bytes'];
        asset = data['id'];
        chunks.clear();
        complete = false;
        active = false;
        return {'next': 0, 'complete': false};
      case 'banner-put':
        chunks[data['index']] = data['data'];
        return {'next': data['index'] + 1};
      case 'banner-commit':
        complete = true;
        return {'ok': true};
      case 'banner-activate':
        active = true;
        return {'ok': true};
      case 'banner-get':
        if (!complete || !active || data['id'] != asset) {
          throw StateError('Not accepted');
        }
        if (data['index'] == null) {
          return {'id': asset, 'bytes': bytes, 'chunks': chunks.length};
        }
        gets++;
        return {'index': data['index'], 'data': chunks[data['index']]};
      default:
        throw StateError('Unexpected operation $action');
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final gif = MediaAsset(
    'preview.gif',
    base64Decode('R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7'),
  );
  test(
    '20 MiB original round trip uses real AES-GCM, tiny profile manifest, no extra local original and detects tampering',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'loopchat-banner-stream-',
      );
      final directory = _BannerDirectory(DeviceIdentity.generate()),
          storage = BannerStorage(directory);
      try {
        final original = Uint8List(RemoteBanner.maxBytes)
          ..setRange(0, gif.bytes.length, gif.bytes);
        final file = await File(
          '${root.path}/original.gif',
        ).writeAsBytes(original);
        final banner = await storage.upload(file, 'original.gif', 'image/gif');
        expect(directory.complete, isTrue);
        expect(directory.active, isFalse);
        await storage.activate(banner);
        final restored = await storage.load(banner);
        expect(restored.length, original.length);
        expect(
          banner.file.sha256,
          (await File(
            '${root.path}/original.gif',
          ).openRead().transform(sha256).first).toString(),
        );
        final entries = await root.list().toList();
        expect(entries.length, 1);
        expect(
          await FileSystemEntity.identical(entries.single.path, file.path),
          isTrue,
        );
        final profile = UserProfile(banner: gif, remoteBanner: banner);
        final encoded = jsonEncode(profile.toJson());
        expect(encoded.length, lessThan(2048));
        expect(
          UserProfile.fromJson(jsonDecode(encoded)).remoteBanner!.file.sha256,
          banner.file.sha256,
        );
        expect(
          jsonEncode(profile.metadata()),
          isNot(contains(banner.file.key)),
        );
        expect(
          jsonEncode(profile.metadata()),
          isNot(contains(banner.file.nonce)),
        );
        expect(directory.chunks.values.every((s) => s.length <= 87412), isTrue);
        final chunk = base64Decode(directory.chunks[0]!);
        chunk[0] ^= 1;
        directory.chunks[0] = base64Encode(chunk);
        await expectLater(storage.load(banner), throwsA(anything));
        expect((await root.list().toList()).length, 1);
        expect(
          () => RemoteBanner.fromJson({...banner.toJson(), 'owner': '../bad'}),
          throwsFormatException,
        );
        final oversize = await File(
          '${root.path}/oversized.gif',
        ).open(mode: FileMode.write);
        await oversize.truncate(RemoteBanner.maxBytes + 1);
        await oversize.close();
        await expectLater(
          storage.upload(
            File('${root.path}/oversized.gif'),
            'oversized.gif',
            'image/gif',
          ),
          throwsFormatException,
        );
        final priorGets = directory.gets;
        await expectLater(
          storage.load(banner, active: () => false),
          throwsStateError,
        );
        expect(directory.gets, priorGets);
      } finally {
        directory.close();
        final prefix = Directory.systemTemp.absolute.path;
        expect(
          root.absolute.path.startsWith('$prefix${Platform.pathSeparator}'),
          isTrue,
        );
        await root.delete(recursive: true);
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  testWidgets(
    'Offline large banners keep preview; synchronous connection errors do not crash profiles and viewing cancels on disposal',
    (tester) async {
      final profile = UserProfile(
        banner: gif,
        remoteBanner: RemoteBanner(
          DeviceIdentity.generate().id,
          'image/gif',
          FileAttachment(
            id: randomId(),
            name: 'banner.gif',
            bytes: MediaAsset.maxBytes + 1,
            sha256: '0' * 64,
            key: base64Encode(randomBytes(32)),
            nonce: base64Encode(randomBytes(8)),
          ),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 320,
            height: 160,
            child: ProfileBanner(
              profile: profile,
              load: (_, active) => throw StateError('Offline'),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(InlineMedia), findsOneWidget);
      bool Function()? enabled;
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        MaterialApp(
          home: ProfileBanner(
            profile: profile,
            load: (_, active) {
              enabled = active;
              return Future.error(StateError('Offline'));
            },
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(enabled!(), isTrue);
      await tester.pumpWidget(const SizedBox());
      expect(enabled!(), isFalse);
      expect(tester.takeException(), isNull);
    },
  );
}
