import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/file_attachment.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/local_media_cache.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/platform/attachment_export.dart';
import 'package:loopchat/platform/file_transfers.dart';
import 'package:loopchat/platform/online_directory.dart';
import 'package:loopchat/ui/file_attachment_card.dart';

class _Controller extends LoopController {
  int downloads = 0, plays = 0;
  _Controller(super.store, super.identity);
  @override
  Future<void> downloadFile(FileAttachment file) async => downloads++;
  @override
  Future<File> openMediaFile(FileAttachment file) async {
    plays++;
    throw const FileSystemException('SIMULATED playback failure');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temporary;
  late LocalMediaCache cache;
  late FileAttachment voice;
  late _Controller controller;
  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('loopchat-voice-export-');
    cache = LocalMediaCache(() async => Directory('${temporary.path}/sealed'));
    voice = await cache.importBytes(
      Uint8List.fromList([1, 2, 3]),
      'Voice note.m4a',
    );
    // Round trip the existing manifest to cover messages from older versions.
    voice = FileAttachment.fromJson(voice.toJson());
    controller = _Controller(MemoryChatStore(), DeviceIdentity.generate());
  });
  tearDown(() async {
    await controller.shutdown();
    controller.dispose();
    await temporary.delete(recursive: true);
  });

  test(
    'Voice exports fail before any dialog, network, cache read or file write',
    () async {
      var cacheReads = 0;
      final unreadCache = LocalMediaCache(() async {
        cacheReads++;
        throw StateError('This cache must not be read');
      });
      final directory = OnlineDirectory(
        controller.identity,
        'wss://voice.example',
      );
      final transfers = FileTransfers(
        directory,
        root: () async {
          cacheReads++;
          throw StateError('This cache must not be read');
        },
      );
      final output = await File(
        '${temporary.path}/keep.txt',
      ).writeAsString('preserve');
      final blocked = throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('Voice messages'),
        ),
      );
      try {
        await expectLater(AttachmentExport.choose(voice), blocked);
        await expectLater(
          AttachmentExport.save(transfers, voice, output.path),
          blocked,
        );
        await expectLater(
          AttachmentExport.saveCached(unreadCache, voice, output.path),
          blocked,
        );
        await expectLater(controller.saveFile(voice, output), blocked);
        await expectLater(controller.exportFile(voice, output.path), blocked);
        expect(controller.downloads, 0);
        expect(cacheReads, 0);
        expect(await output.readAsString(), 'preserve');
        // Playback's authenticated decryption path still works without export.
        expect(await cache.bytes(voice), [1, 2, 3]);
      } finally {
        transfers.close();
        directory.close();
      }
    },
  );

  test(
    'Normal audio and document attachments still export verified bytes',
    () async {
      for (final name in ['music.m4a', 'song.mp3', 'document.pdf']) {
        final bytes = Uint8List.fromList([4, 5, 6, 7]);
        final file = await cache.importBytes(bytes, name);
        final output = File('${temporary.path}/$name');
        await AttachmentExport.saveCached(cache, file, output.path);
        expect(await output.readAsBytes(), bytes);
      }
    },
  );

  test(
    'iPhone/iPad Files export copies verified bytes and cleans staging on save, cancel and error',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        messenger.setMockMethodCallHandler(AttachmentExport.channel, null);
      });
      final bytes = Uint8List.fromList([7, 8, 9, 10]);
      final attachment = await cache.importBytes(bytes, 'document.pdf');
      final destination = await AttachmentExport.choose(attachment);
      expect(destination, isNotNull);
      for (final outcome in ['save', 'cancel', 'error']) {
        String? staging;
        messenger.setMockMethodCallHandler(AttachmentExport.channel, (
          call,
        ) async {
          expect(call.method, 'export');
          staging = (call.arguments as Map)['path'] as String;
          expect(await File(staging!).readAsBytes(), bytes);
          if (outcome == 'error') {
            throw PlatformException(code: 'simulated_provider_failure');
          }
          return outcome == 'save';
        });
        final exporting = AttachmentExport.saveCached(
          cache,
          attachment,
          destination!,
        );
        if (outcome == 'error') {
          await expectLater(exporting, throwsA(isA<PlatformException>()));
        } else {
          await exporting;
        }
        expect(staging, isNotNull);
        expect(await File(staging!).exists(), false);
        expect(await File(staging!).parent.exists(), false);
        expect(await cache.bytes(attachment), bytes);
      }
      await expectLater(AttachmentExport.choose(voice), throwsStateError);
    },
  );

  testWidgets(
    'DM and server voice cards keep Play and hide saving for senders and recipients',
    (tester) async {
      for (final mine in [false, true]) {
        for (final server in [false, true]) {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: FileAttachmentCard(
                  key: UniqueKey(),
                  controller: controller,
                  message: ChatMessage(
                    id: randomId(),
                    senderId: mine ? controller.identity.id : randomId(),
                    peerId: controller.identity.id,
                    communityServerId: server ? randomId() : null,
                    groupId: server ? randomId() : null,
                    text: '',
                    timestamp: 1,
                    file: voice,
                    fileUploaded: true,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('Play voice message'), findsOneWidget);
          expect(find.byIcon(Icons.download_outlined), findsNothing);
          expect(
            find.byTooltip('Download and save ${voice.name}'),
            findsNothing,
          );
        }
      }
      await tester.tap(find.text('Play voice message'));
      await tester.pumpAndSettle();
      expect(controller.plays, 1);
      expect(
        find.text(
          'Couldn’t prepare playback. Check free storage and tap Play to retry.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('download the original'), findsNothing);
      expect(find.text('Play voice message'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('Uploaded audio files retain playback and download controls', (
    tester,
  ) async {
    final file = FileAttachment.fromJson({
      ...voice.toJson(),
      'name': 'music.m4a',
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FileAttachmentCard(
            controller: controller,
            message: ChatMessage(
              id: randomId(),
              peerId: controller.identity.id,
              senderId: randomId(),
              text: '',
              timestamp: 1,
              file: file,
              fileUploaded: true,
            ),
          ),
        ),
      ),
    );
    expect(find.text('Play audio'), findsOneWidget);
    expect(find.byTooltip('Download and save music.m4a'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
