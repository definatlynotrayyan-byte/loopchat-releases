import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart' as hash;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/file_attachment.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/profile.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/platform/file_transfers.dart';
import 'package:loopchat/platform/online_directory.dart';
import 'package:loopchat/ui/file_attachment_card.dart';
import 'package:loopchat/ui/file_image_preview.dart';
import 'package:loopchat/ui/photo_camera.dart';

final _pixel = base64Decode(
  'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
);
FileAttachment _file(String name, Uint8List bytes) => FileAttachment(
  id: randomId(),
  name: name,
  bytes: bytes.length,
  sha256: hash.sha256.convert(bytes).toString(),
  key: base64Encode(randomBytes(32)),
  nonce: base64Encode(randomBytes(8)),
);

class _Chunks extends OnlineDirectory {
  final Map<int, String> chunks = {};
  int reads = 0;
  _Chunks(DeviceIdentity identity) : super(identity, 'wss://photos.example');
  @override
  Future<Map<String, dynamic>> call(
    String action,
    Map<String, dynamic> data,
  ) async {
    expect(action, 'file-get');
    reads++;
    return {'index': data['index'], 'data': chunks[data['index']]};
  }
}

class _PreviewController extends LoopController {
  _PreviewController(super.store, super.identity);
  @override
  Future<Uint8List> imageFilePreview(
    FileAttachment file,
    bool Function() active,
  ) async => _pixel;
}

class _Camera implements PhotoCameraSession {
  int starts = 0, captures = 0;
  bool closed = false;
  Completer<void>? pending;
  @override
  Future<void> start() async {
    starts++;
    await pending?.future;
  }

  @override
  Widget preview() =>
      const ColoredBox(key: Key('fakeCameraPreview'), color: Colors.teal);
  @override
  Future<MediaAsset> capture() async {
    captures++;
    return MediaAsset('Camera.gif', _pixel);
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DeviceIdentity identity;
  setUpAll(() => identity = DeviceIdentity.generate());

  test(
    'REAL AES-GCM preview / SIMULATED cloud: >2 MiB photo uses no receiving disk cache; tampering and cancellation fail',
    () async {
      final temporary = await Directory.systemTemp.createTemp(
        'loopchat-photo-check-',
      );
      final root = Directory('${temporary.path}/no-receiving-cache');
      final bytes = Uint8List(3 * 1024 * 1024);
      for (var i = 0; i < bytes.length; i++) {
        bytes[i] = i % 251;
      }
      final file = _file('Holiday.JPG', bytes), directory = _Chunks(identity);
      final transfer = FileTransfers(directory, root: () async => root);
      try {
        for (var index = 0; index < file.chunks; index++) {
          final part = bytes.sublist(
            index * FileAttachment.chunkSize,
            index * FileAttachment.chunkSize + file.chunkLength(index),
          );
          directory.chunks[index] = base64Encode(
            await file.encrypt(index, part),
          );
        }
        expect(await transfer.imagePreview(file), orderedEquals(bytes));
        expect(
          await root.exists(),
          false,
          reason: 'Viewing a photo must not save a received copy',
        );
        directory.reads = 0;
        await expectLater(
          transfer.imagePreview(file, active: () => directory.reads == 0),
          throwsA(isA<TransferPaused>()),
        );
        expect(directory.reads, 1);
        final damaged = base64Decode(directory.chunks[0]!)..[0] ^= 1;
        directory.chunks[0] = base64Encode(damaged);
        await expectLater(transfer.imagePreview(file), throwsA(anything));
        expect(await root.exists(), false);
        expect(_file('Voice note.m4a', _pixel).voiceRecording, true);
        expect(_file('image.png.exe', _pixel).imageCandidate, false);
      } finally {
        directory.close();
        transfer.close();
        await temporary.delete(recursive: true);
      }
    },
  );

  test(
    'REAL disk/AES staging preserves legacy caches and rejects a changing source without orphan files',
    () async {
      final temporary = await Directory.systemTemp.createTemp(
        'loopchat-stage-check-',
      );
      final sender = Directory('${temporary.path}/sender');
      final legacy = Directory('${temporary.path}/legacy');
      final bytes = Uint8List(3 * 1024 * 1024);
      for (var i = 0; i < bytes.length; i++) {
        bytes[i] = i % 251;
      }
      final source = await File(
        '${temporary.path}/photo.png',
      ).writeAsBytes(bytes);
      final directory = _Chunks(identity);
      try {
        final clock = Stopwatch()..start();
        final file = await FileTransfers.stage(
          source,
          root: () async => sender,
        );
        clock.stop();
        final folder = Directory('${sender.path}/${file.id}');
        expect(
          (await folder.list().toList()).map((f) => f.uri.pathSegments.last),
          ['sealed.chunks'],
        );
        final compact = FileTransfers(directory, root: () async => sender);
        expect(
          hash.sha256.convert(await compact.imagePreview(file)).toString(),
          file.sha256,
        );
        await compact.download(file); // Own recording can play before upload.
        expect(directory.reads, 0);
        final legacyFolder = await Directory(
          '${legacy.path}/${file.id}',
        ).create(recursive: true);
        final input = await File('${folder.path}/sealed.chunks').open();
        try {
          for (var index = 0; index < file.chunks; index++) {
            await File(
              '${legacyFolder.path}/$index.chunk',
            ).writeAsBytes(await input.read(file.chunkLength(index) + 16));
          }
        } finally {
          await input.close();
        }
        final oldCache = FileTransfers(directory, root: () async => legacy);
        expect(
          hash.sha256.convert(await oldCache.imagePreview(file)).toString(),
          file.sha256,
        );
        expect(directory.reads, 0);
        final failedRoot = Directory('${temporary.path}/failed-stage');
        var changed = false;
        await expectLater(
          FileTransfers.stage(
            source,
            root: () async => failedRoot,
            progress: (_, _) {
              if (changed) return;
              changed = true;
              final edit = source.openSync(mode: FileMode.append);
              try {
                edit.writeByteSync(42);
              } finally {
                edit.closeSync();
              }
            },
          ),
          throwsStateError,
        );
        expect(await failedRoot.list().isEmpty, true);
        await File('../reports/v026-photo-preparation.json').writeAsString(
          jsonEncode({
            'kind':
                'Local 3 MiB disk/AES preparation only; not an internet-upload or physical-tablet benchmark',
            'bytes': file.bytes,
            'preparationMilliseconds': clock.elapsedMilliseconds,
            'stagingFiles': 1,
            'legacyCacheCompatible': true,
            'receivedPreviewCacheCreated': false,
          }),
        );
        compact.close();
        oldCache.close();
      } finally {
        directory.close();
        await temporary.delete(recursive: true);
      }
    },
  );

  testWidgets(
    'SIMULATED photo/voice chat cards use photo and player UI instead of a generic file icon',
    (tester) async {
      final controller = _PreviewController(MemoryChatStore(), identity);
      final image = _file('holiday.JPG', _pixel),
          voice = _file('Voice note.m4a', _pixel);
      ChatMessage message(FileAttachment file) => ChatMessage(
        id: randomId(),
        peerId: identity.id,
        senderId: identity.id,
        text: '',
        timestamp: 1,
        file: file,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                FileAttachmentCard(
                  controller: controller,
                  message: message(image),
                ),
                FileAttachmentCard(
                  controller: controller,
                  message: message(voice),
                ),
              ],
            ),
          ),
        ),
      );
      // Native codec completion needs the real event loop in a widget test.
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      await tester.pumpAndSettle();
      expect(find.byType(FileImagePreview), findsOneWidget);
      expect(find.byType(RawImage), findsOneWidget);
      expect(find.text('Voice message'), findsOneWidget);
      expect(find.text('Play voice message'), findsOneWidget);
      expect(find.byIcon(Icons.insert_drive_file_outlined), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(controller.shutdown);
      controller.dispose();
    },
  );

  testWidgets(
    'SIMULATED camera: review before send, release after capture, cancel and background never send',
    (tester) async {
      final sessions = <_Camera>[];
      MediaAsset? accepted;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  accepted = await showDialog<MediaAsset>(
                    context: context,
                    builder: (_) => PhotoCamera(
                      createSession: () {
                        final camera = _Camera();
                        sessions.add(camera);
                        return camera;
                      },
                    ),
                  );
                },
                child: const Text('Open camera'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open camera'));
      await tester.pumpAndSettle();
      expect(sessions.single.starts, 1);
      await tester.tap(find.text('Capture'));
      await tester.pumpAndSettle();
      expect(sessions.single.closed, true);
      expect(accepted, isNull);
      await tester.tap(find.text('Use photo'));
      await tester.pumpAndSettle();
      expect(accepted?.name, 'Camera.gif');
      accepted = null;
      await tester.tap(find.text('Open camera'));
      await tester.pumpAndSettle();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pumpAndSettle();
      expect(sessions.last.closed, true);
      expect(sessions.last.captures, 0);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Start camera'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(accepted, isNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'SIMULATED initial camera permission does not cancel its own capture session',
    (tester) async {
      final camera = _Camera()..pending = Completer<void>();
      await tester.pumpWidget(
        MaterialApp(home: PhotoCamera(createSession: () => camera)),
      );
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(camera.closed, false);
      camera.pending!.complete();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Capture'), findsOneWidget);
      expect(camera.starts, 1);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(camera.closed, true);
      expect(tester.takeException(), isNull);
    },
  );
}
