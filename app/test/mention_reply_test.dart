import 'support/fonts.dart';
import 'dart:io';
import 'dart:async';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/alert_policy.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/message_mentions.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/usage_agreement.dart';
import 'package:loopchat/platform/chat_notifications.dart';
import 'package:loopchat/ui/mention_composer.dart';
import 'package:loopchat/ui/mention_suggestions.dart';
import 'package:loopchat/ui/message_index.dart';
import 'package:loopchat/ui/message_row.dart';
import 'package:loopchat/ui/message_text.dart';
import 'package:loopchat/ui/reply_preview.dart';
import 'package:loopchat/ui/loopchat_app.dart';

class _IncomingController extends LoopController {
  final inbox = StreamController<ChatMessage>.broadcast();
  _IncomingController(super.store, super.identity);
  @override
  Stream<ChatMessage> get receivedMessages => inbox.stream;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final self = 'a' * 64, peer = 'b' * 64;
  ChatMessage original({String chat = 'group', String? server}) => ChatMessage(
    id: 'original',
    peerId: peer,
    groupId: chat,
    communityServerId: server,
    senderId: self,
    text: 'Wanna come over tonight?',
    timestamp: 1,
    timelineOrder: 1,
  );
  ChatMessage reply({
    String chat = 'group',
    String? server,
    String text = "I'll check!",
    String id = 'reply',
  }) => ChatMessage(
    id: id,
    peerId: peer,
    groupId: chat,
    communityServerId: server,
    senderId: peer,
    text: text,
    timestamp: 2,
    timelineOrder: 2,
    replyTo: 'original',
  );

  test(
    'Composer keeps immutable identities through editing, duplicate names and draft restoration',
    () {
      final c = MentionEditingController(label: (_) => 'Maya');
      addTearDown(c.dispose);
      c.text = '@ma';
      c.insertMention('<@$peer>', 'Maya', 0, 3);
      expect(c.text, '@Maya ');
      expect(c.messageText, '<@$peer> ');
      c.value = TextEditingValue(
        text: 'Hey ${c.text}',
        selection: const TextSelection.collapsed(offset: 4),
      );
      expect(c.messageText, 'Hey <@$peer> ');
      c.insertMention('<@$self>', 'Maya', c.text.length, c.text.length);
      expect(c.text, 'Hey @Maya @Maya ');
      expect(c.messageText, 'Hey <@$peer> <@$self> ');
      final saved = c.messageText;
      c.clear();
      c.text = saved;
      expect(c.text, 'Hey @Maya @Maya ');
      expect(c.messageText, saved);
      c.value = c.value.copyWith(
        text: 'Hey @May @Maya ',
        selection: const TextSelection.collapsed(offset: 8),
      );
      expect(
        c.messageText,
        'Hey @May <@$self> ',
        reason: 'Editing a name must never retarget an account',
      );
      c.clear();
      c.text = 'Maya is plain text';
      expect(c.messageText, c.text);
    },
  );

  test(
    'Pasted tokens map both selection ends and stay intact during IME composition',
    () {
      final c = MentionEditingController(label: (_) => 'Zoë 😎');
      addTearDown(c.dispose);
      final raw = 'Hi <@$peer>!';
      c.value = TextEditingValue(
        text: raw,
        selection: TextSelection(baseOffset: 3, extentOffset: raw.length),
      );
      expect(c.text, 'Hi @Zoë 😎!');
      expect(
        c.selection,
        TextSelection(baseOffset: 3, extentOffset: c.text.length),
      );
      expect(c.messageText, raw);
      c.clear();
      c.value = const TextEditingValue(
        text: '@ma',
        selection: TextSelection.collapsed(offset: 3),
        composing: TextRange(start: 0, end: 3),
      );
      expect(c.value.composing, const TextRange(start: 0, end: 3));
      expect(c.text, '@ma');
    },
  );

  testWidgets(
    'Choosing a mention displays a name and serializes the chosen identity',
    (tester) async {
      final c = MentionEditingController(label: (_) => 'Maya')..text = '@ma';
      final focus = FocusNode();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                MentionSuggestions(
                  controller: c,
                  focus: focus,
                  candidates: [MentionCandidate('<@$peer>', 'Maya')],
                ),
                TextField(controller: c, focusNode: focus),
              ],
            ),
          ),
        ),
      );
      await tester.tap(find.text('@Maya'));
      await tester.pump();
      expect(c.text, '@Maya ');
      expect(c.messageText, '<@$peer> ');
      expect(find.textContaining(peer), findsNothing);
      await tester.enterText(find.byType(TextField), '@Maya hi');
      expect(c.messageText, '<@$peer> hi');
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      focus.dispose();
    },
  );

  test(
    'Replies ping only the original author within the same conversation and count once',
    () {
      final source = original(), response = reply();
      expect(messageNeedsAttention(response, self, original: source), isTrue);
      expect(messageNeedsAttention(response, peer, original: source), isFalse);
      expect(
        messageNeedsAttention(reply(chat: 'elsewhere'), self, original: source),
        isFalse,
      );
      expect(
        messageNeedsAttention(
          reply(server: 'other-server'),
          self,
          original: source,
        ),
        isFalse,
      );
      expect(messageNeedsAttention(response, self), isFalse);
      final store = MemoryChatStore()
        ..messages.addAll([response, source, reply()]);
      final index = MessageIndex(store, self);
      expect(index.mentions['group'], hasLength(1));
      store.social.readOrder['group'] = 2;
      index.refresh(store, self);
      expect(index.mentions['group'], isNull);
    },
  );

  test(
    'Role tokens remain atomic through formatting and quoted mentions never ping',
    () {
      final role = '_a_b_' * 4 + 'abcd';
      expect(role.length, 24);
      expect(MessageMentions.parse('<@&$role>').roles, {role});
      for (final text in [
        '`<@$self>`',
        '> <@$self>',
        '↪ Forwarded\n<@$self>',
      ]) {
        expect(messageMentionsAccount(reply(text: text), self), isFalse);
      }
    },
  );

  testWidgets(
    'One native ding per message; mute, DND, disabled sounds and own messages remain silent',
    (tester) async {
      final identity = DeviceIdentity.generate(), store = MemoryChatStore();
      store.social.notifications = true;
      store.social.notificationSounds = true;
      final c = LoopController(store, identity);
      final n = ChatNotifications(c, openConversation: (_) {}, android: true);
      final calls = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('dev.loopchat/push'),
        (call) async {
          calls.add(call.method);
          return null;
        },
      );
      final m = reply();
      await n.playInAppMessageSound(m);
      await n.playInAppMessageSound(m);
      expect(calls.where((name) => name == 'messageSound'), hasLength(1));
      store.social.doNotDisturb = true;
      await n.playInAppMessageSound(reply(id: 'dnd'));
      store.social.doNotDisturb = false;
      store.social.mutedConversations.add('group');
      await n.playInAppMessageSound(reply(id: 'muted'));
      store.social.mutedConversations.clear();
      store.blocked.add(peer);
      await n.playInAppMessageSound(reply(id: 'blocked'));
      store.blocked.clear();
      store.social.notificationSounds = false;
      await n.playInAppMessageSound(reply(id: 'quiet'));
      expect(calls.where((name) => name == 'messageSound'), hasLength(1));
      store.social.notificationSounds = true;
      await n.playInAppMessageSound(
        ChatMessage(
          id: 'mine',
          peerId: peer,
          senderId: identity.id,
          text: 'mine',
          timestamp: 3,
        ),
      );
      expect(calls.where((name) => name == 'messageSound'), hasLength(1));
      n.dispose();
      await tester.pump();
      await tester.runAsync(c.shutdown);
      c.dispose();
      messenger.setMockMethodCallHandler(
        const MethodChannel('dev.loopchat/push'),
        null,
      );
    },
  );

  for (final notifyWhileViewing in [false, true]) {
    testWidgets(
      'Actual open DM resolves mentions, renders replies and dings once; notify while viewing=$notifyWhileViewing',
      (tester) async {
        tester.view.physicalSize = const Size(1100, 760);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final identity = DeviceIdentity.generate();
        final store = MemoryChatStore()
          ..profileName = 'Alex'
          ..agreementVersion = usageAgreementVersion
          ..agreementAcceptedAt = 1;
        store.social.notificationPromptDismissed = true;
        store.social.notifications = true;
        store.social.notificationSounds = true;
        store.social.notifyWhileViewing = notifyWhileViewing;
        store.social.drafts[peer] = '<@$peer> draft';
        store.friends[peer] = Friend(peer, 'Maya', identity.certificate);
        store.messages.add(
          ChatMessage(
            id: 'original',
            peerId: peer,
            senderId: identity.id,
            text: 'Wanna come over tonight?',
            timestamp: 1,
            timelineOrder: 1,
          ),
        );
        final c = _IncomingController(store, identity);
        final sounds = <String>[];
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(
          const MethodChannel('dev.loopchat/background'),
          (call) async {
            if (call.method == 'messageSound') sounds.add(call.method);
            return null;
          },
        );
        messenger.setMockMethodCallHandler(
          const MethodChannel('dev.loopchat/push'),
          (call) async {
            if (call.method == 'messageSound') sounds.add(call.method);
            return null;
          },
        );
        messenger.setMockMethodCallHandler(
          const MethodChannel('dexterous.com/flutter/local_notifications'),
          (call) async => call.method == 'initialize' ? true : null,
        );
        await tester.pumpWidget(
          LoopChatApp(controller: c, initialConversation: peer),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining(peer), findsNothing);
        final editor = tester
            .widgetList<TextField>(find.byType(TextField))
            .firstWhere((f) => f.controller is MentionEditingController);
        expect(editor.controller!.text, '@Maya draft');
        expect(
          (editor.controller! as MentionEditingController).messageText,
          '<@$peer> draft',
        );
        final response = ChatMessage(
          id: 'reply',
          peerId: peer,
          senderId: peer,
          text: '<@${identity.id}> I’ll check!',
          timestamp: 2,
          timelineOrder: 2,
          replyTo: 'original',
        );
        store.messages.add(response);
        c.notifyListeners();
        c.inbox.add(response);
        await tester.pumpAndSettle();
        expect(find.textContaining(identity.id), findsNothing);
        expect(find.byType(ChatReplyPreview), findsOneWidget);
        expect(
          tester
              .widgetList<ChatMessageRow>(find.byType(ChatMessageRow))
              .where((row) => row.mentioned),
          hasLength(1),
        );
        expect(sounds, ['messageSound']);
        c.inbox.add(response);
        await tester.pumpAndSettle();
        expect(sounds, ['messageSound']);
        expect(
          find.byType(SnackBar),
          findsNothing,
          reason: 'The currently viewed DM should ding without an extra popup',
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(c.shutdown);
        await c.inbox.close();
        c.dispose();
        messenger.setMockMethodCallHandler(
          const MethodChannel('dev.loopchat/background'),
          null,
        );
        messenger.setMockMethodCallHandler(
          const MethodChannel('dev.loopchat/push'),
          null,
        );
        messenger.setMockMethodCallHandler(
          const MethodChannel('dexterous.com/flutter/local_notifications'),
          null,
        );
      },
    );
  }
  setUpAll(() async {
    final font = File(uiFont);
    if (await font.exists()) {
      await (FontLoader(
        'Segoe UI',
      )..addFont(font.readAsBytes().then(ByteData.sublistView))).load();
    }
  });
  for (final size in [
    const Size(960, 400),
    const Size(360, 500),
    const Size(320, 650),
  ]) {
    testWidgets('Reply connector, author and gold mention row at $size', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final key = GlobalKey();
      final source = original();
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeData.dark().copyWith(
              scaffoldBackgroundColor: const Color(0xff17191c),
              textTheme: ThemeData.dark().textTheme.apply(
                fontFamily: 'Segoe UI',
              ),
            ),
            home: MediaQuery(
              data: MediaQueryData(
                size: size,
                textScaler: TextScaler.linear(size.width == 320 ? 2 : 1),
              ),
              child: Scaffold(
                body: Column(
                  children: [
                    const SizedBox(height: 20),
                    ChatMessageRow(
                      avatar: const CircleAvatar(child: Text('M')),
                      name: 'Maya',
                      time: '10:58 AM',
                      nameColor: Colors.lightBlueAccent,
                      grouped: false,
                      mine: false,
                      mentioned: true,
                      replyPreview: ChatReplyPreview(
                        author: 'Alex',
                        avatar: const CircleAvatar(child: Text('A')),
                        text: replySnippet(
                          source,
                          user: (_) => 'Alex',
                          role: (_) => 'Role',
                        ),
                      ),
                      content: MessageText(
                        '<@$self> I’ll check!',
                        mentionLabel: (_) => 'Alex',
                      ),
                      openProfile: () {},
                      reply: () {},
                      react: () {},
                      menu: () {},
                    ),
                    MessageText(
                      '@everyone @here <@&${'r' * 24}>',
                      mentionLabel: (_) => 'Friends',
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(MentionChip), findsNWidgets(4));
      expect(find.textContaining(self), findsNothing);
      expect(
        tester.getTopLeft(find.byType(ChatReplyPreview)).dy,
        lessThan(tester.getTopLeft(find.text('Maya')).dy),
      );
      expect(tester.takeException(), isNull);
      if (size.width == 960) {
        await tester.runAsync(() async {
          final boundary =
              key.currentContext!.findRenderObject() as RenderRepaintBoundary;
          final shot = await boundary.toImage();
          final png = await shot.toByteData(format: ui.ImageByteFormat.png);
          await File(
            '../reports/mention-reply-preview.png',
          ).writeAsBytes(png!.buffer.asUint8List());
          shot.dispose();
        });
      }
    });
  }
}
