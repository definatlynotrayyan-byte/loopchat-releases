import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/account.dart';
import 'package:loopchat/core/gifs.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/profile.dart';
import 'package:loopchat/core/file_attachment.dart';
import 'package:loopchat/core/snapshot_writer.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/usage_agreement.dart';
import 'package:loopchat/platform/mailbox_engine.dart';
import 'package:loopchat/platform/vault.dart';
import 'package:loopchat/ui/loopchat_app.dart';
import 'mailbox_test.dart' show TestDirectory;

class PausedSendController extends LoopController {
  final release = Completer<void>();
  PausedSendController(super.store, super.identity);
  @override
  Future<void> send(
    String destination,
    String text, {
    String? replyTo,
    MediaAsset? media,
    GifBookmark? gif,
    FileAttachment? file,
    bool clearDraft = false,
    void Function(ChatMessage)? onQueued,
  }) async {
    await super.send(
      destination,
      text,
      replyTo: replyTo,
      media: media,
      gif: gif,
      file: file,
      clearDraft: clearDraft,
      onQueued: onQueued,
    );
    await release.future;
  }
}

class SaveFailure extends MemoryChatStore {
  bool fail = false;
  @override
  Future<void> save() async {
    if (fail) throw StateError('Simulated local write failure');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DeviceIdentity alice, bob;
  setUpAll(() {
    alice = DeviceIdentity.generate();
    bob = DeviceIdentity.generate();
  });

  test(
    'Black and white themes keep dialog actions readable without replacing the chosen accent',
    () {
      for (final sample in [(false, Colors.black), (true, Colors.white)]) {
        final theme = loopTheme(sample.$1, accent: sample.$2);
        final foreground = theme.textButtonTheme.style!.foregroundColor!
            .resolve({})!;
        final a = foreground.computeLuminance(),
            b = theme.colorScheme.surface.computeLuminance();
        final contrast = a > b ? (a + .05) / (b + .05) : (b + .05) / (a + .05);
        expect(contrast, greaterThanOrEqualTo(4.5));
        expect(theme.colorScheme.primary, sample.$2);
      }
    },
  );

  testWidgets(
    'Composer clears at durable queue confirmation before a delayed send finishes; identical next draft survives',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = MemoryChatStore()
        ..agreementVersion = usageAgreementVersion
        ..agreementAcceptedAt = 1;
      store.friends[bob.id] = Friend(bob.id, 'Test friend', bob.certificate);
      final c = PausedSendController(store, alice);
      await tester.pumpWidget(
        LoopChatApp(controller: c, initialConversation: bob.id),
      );
      await tester.pumpAndSettle();
      final field = find.byType(TextField).last;
      await tester.enterText(field, 'hello boi');
      await tester.pump();
      await tester.tap(find.byKey(const Key('squareSend')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(store.messages.single.text, 'hello boi');
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      expect(store.social.drafts[bob.id], isNull);
      await tester.enterText(field, 'hello boi');
      c.release.complete();
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, 'hello boi');
      expect(store.messages, hasLength(1));
      await tester.pump(const Duration(milliseconds: 500));
      expect(store.social.drafts[bob.id], 'hello boi');
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(c.shutdown);
      c.dispose();
    },
  );

  test(
    'Local save failure retains the draft and does not confirm queueing',
    () async {
      final store = SaveFailure()
        ..agreementVersion = usageAgreementVersion
        ..agreementAcceptedAt = 1;
      store.friends[bob.id] = Friend(bob.id, 'Bob', bob.certificate);
      store.social.drafts[bob.id] = 'keep this';
      store.fail = true;
      final c = LoopController(store, alice);
      var confirmed = false;
      await expectLater(
        c.send(
          bob.id,
          'keep this',
          clearDraft: true,
          onQueued: (_) => confirmed = true,
        ),
        throwsStateError,
      );
      expect(confirmed, isFalse);
      expect(store.messages, isEmpty);
      expect(store.social.drafts[bob.id], 'keep this');
      await c.shutdown();
      c.dispose();
    },
  );

  for (final media in [false, true]) {
    test(
      'REAL JWE / SIMULATED service: exhausted live retries recover through durable ${media ? 'GIF' : 'text'} inbox without manual Retry',
      () async {
        final source = MemoryChatStore(),
            target = MemoryChatStore(),
            rows = <String, List<Map<String, dynamic>>>{};
        source.friends[bob.id] = Friend(bob.id, 'Bob', bob.certificate)
          ..supportsMailbox = true;
        target.friends[alice.id] = Friend(alice.id, 'Alice', alice.certificate)
          ..supportsMailbox = true;
        final m = ChatMessage(
          id: randomId(),
          peerId: bob.id,
          senderId: alice.id,
          text: 'recover me',
          timestamp: 123,
          delivery: Delivery.failed,
          media: media
              ? MediaAsset(
                  'tiny.gif',
                  base64Decode(
                    'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
                  ),
                )
              : null,
        )..sendAttempts = 5;
        source.messages.add(m);
        final a = MailboxEngine(
          source,
          alice,
          TestDirectory(alice, rows),
          received: (_) {},
          changed: () {},
          live: (_) => false,
        );
        final b = MailboxEngine(
          target,
          bob,
          TestDirectory(bob, rows),
          received: (_) {},
          changed: () {},
          live: (_) => false,
        );
        try {
          await a.sync();
          expect(m.mailboxUploaded, isTrue);
          expect(m.delivery, Delivery.sent);
          await b.sync();
          await b.sync();
          expect(target.messages, hasLength(1));
          expect(target.messages.single.id, m.id);
          expect(target.messages.single.timestamp, 123);
          if (media) {
            expect(target.messages.single.media!.bytes, m.media!.bytes);
          }
          await a.sync();
          expect(m.delivery, Delivery.delivered);
        } finally {
          await a.close();
          await b.close();
        }
      },
    );
  }

  test(
    'Snapshot bursts coalesce into two writes; callers await their durable state and errors remain recoverable',
    () async {
      final release = Completer<void>(),
          began = Completer<void>(),
          states = <int>[];
      final writer = SnapshotWriter<int>((value) async {
        states.add(value);
        if (value == 0) {
          began.complete();
          await release.future;
        }
        if (value == 101) throw StateError('Simulated disk failure');
      });
      final first = writer.save(0);
      await began.future;
      final rest = [for (var i = 1; i <= 100; i++) writer.save(i)];
      var done = false;
      final flushing = writer.flush().then((_) => done = true);
      await Future<void>.delayed(Duration.zero);
      expect(done, isFalse);
      expect(states, [0]);
      release.complete();
      await Future.wait([first, ...rest]);
      await flushing;
      expect(states, [0, 100]);
      await expectLater(writer.save(101), throwsStateError);
      await writer.save(102);
      await writer.flush();
      expect(states.last, 102);
    },
  );

  test(
    'REAL AES vault: burst saves reopen with latest draft and original identity',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'loopchat-send-vault-',
      );
      final credentials = AccountCredentials(alice, randomBytes(32));
      final vault = await EncryptedVault.openAccount(
        credentials,
        supportDirectory: directory,
      );
      var writes = 0;
      vault.onSaved = () => writes++;
      try {
        final saves = <Future<void>>[];
        for (var n = 0; n < 30; n++) {
          vault.social.drafts[bob.id] = 'draft $n';
          saves.add(vault.save());
        }
        await Future.wait(saves);
        await vault.flush();
        final reopened = await EncryptedVault.openAccount(
          credentials,
          supportDirectory: directory,
          requireExisting: true,
        );
        expect(reopened.social.drafts[bob.id], 'draft 29');
        expect(reopened.identity.id, alice.id);
        expect(writes, lessThanOrEqualTo(2));
      } finally {
        await vault.eraseLocalData(eraseLegacyKeys: false);
        await directory.delete();
      }
    },
  );
}
