import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'package:crypto/crypto.dart' as hashes;
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/gifs.dart';
import 'package:loopchat/core/mailbox_crypto.dart';
import 'package:loopchat/core/social.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/platform/community_client.dart';
import 'package:loopchat/platform/online_directory.dart';
import 'package:loopchat/platform/file_transfers.dart';
import 'package:loopchat/ui/message_index.dart';

class _CommunityStore extends MemoryChatStore {
  bool failNext = false;
  int saves = 0;
  @override
  Future<void> save() async {
    saves++;
    if (failNext) {
      failNext = false;
      throw StateError('Simulated disk failure');
    }
  }
}

class _Network {
  final List<DeviceIdentity> people;
  final server = randomId(), channel = randomId();
  final messages = <Map<String, dynamic>>[];
  final receipts = <String, Map<String, dynamic>>{};
  final files = <String, Map<String, dynamic>>{};
  Completer<void>? holdUpload;
  Completer<void>? holdSend, sendStarted;
  String? holdSender;
  int receiptVersion = 0, ackCalls = 0;
  int version = 1;
  String? deniedSender, failingSender, hiddenHistory;
  int? sendStatus;
  bool loseAcceptance = false,
      acceptanceOffline = false,
      supportsMentions = false;
  Map<String, dynamic>? safety;
  _Network(this.people);
  Map<String, dynamic> view([DeviceIdentity? actor]) => {
    'id': server,
    'owner': people.first.id,
    'name': 'Friends',
    'description': 'A community',
    'revision': version,
    'public': false,
    'rules': '',
    'rulesVersion': 1,
    'permissions': ['view', 'history', 'send'],
    if (safety != null) 'safety': safety,
    'members': {
      for (final p in people)
        p.id: {
          'roles': <String>[],
          'name': 'Member',
          'username': 'member',
          'nickname': '',
        },
    },
    'roles': {
      'everyone': {
        'id': 'everyone',
        'name': 'Everyone',
        'position': 0,
        'allow': ['view', 'history', 'send'],
        'deny': <String>[],
        'color': 0xff69dbbd,
      },
    },
    'categories': <String, dynamic>{},
    'channels': {
      channel: {
        'id': channel,
        'name': 'general',
        'type': 'text',
        'topic': '',
        'slowMode': 0,
        'category': null,
        'overrides': <String, dynamic>{},
        'permissions': [
          'view',
          'history',
          'react',
          'upload',
          'voiceMessage',
          if (actor?.id != deniedSender) 'send',
          if (actor?.id == people.first.id) ...['pin', 'manageMessage'],
        ],
      },
    },
  };
  Future<Map<String, dynamic>> call(
    DeviceIdentity actor,
    Map<String, dynamic> d,
  ) async {
    switch (d['op']) {
      case 'sync':
        return {
          'version': version,
          'features': [
            'controls-v1',
            'media-v1',
            'acceptance-v1',
            if (supportsMentions) 'mentions-v1',
          ],
          'servers': d['version'] == version ? null : [view(actor)],
          'heads': {
            channel: messages
                .where((m) => (m['envelopes'] as Map).containsKey(actor.id))
                .fold<int>(
                  0,
                  (head, m) => m['sequence'] > head ? m['sequence'] : head,
                ),
          },
          'receiptVersion': actor.id == people.first.id ? receiptVersion : 0,
        };
      case 'channel':
        final target = d['target'] == null
            ? null
            : messages.firstWhere((m) => m['id'] == d['target']);
        return {
          'revision': version,
          'recipients': {
            for (final p in people)
              if (target == null ||
                  (target['envelopes'] as Map).containsKey(p.id) ||
                  p.id == actor.id)
                p.id: {'certificate': p.certificate},
          },
        };
      case 'send-status':
        if (acceptanceOffline) throw OnlineServiceException(503, 'Offline');
        final saved = messages.where((m) => m['id'] == d['id']).firstOrNull;
        if (saved == null || saved['from'] != actor.id) {
          return {'accepted': false};
        }
        final envelopes =
            (saved['envelopes'] as Map).entries
                .map((e) => [e.key, e.value])
                .toList()
              ..sort(
                (a, b) => (a.first as String).compareTo(b.first as String),
              );
        final input = saved['attachment'] == null
            ? envelopes
            : {
                'attachment': saved['attachment'],
                'voice': saved['voice'] == true,
                'envelopes': envelopes,
              };
        if (hashes.sha256.convert(utf8.encode(jsonEncode(input))).toString() !=
            d['hash']) {
          return {'accepted': false};
        }
        return {
          'accepted': true,
          'sequence': saved['sequence'],
          'receivedAt': saved['receivedAt'],
        };
      case 'send':
        if (actor.id == holdSender) {
          if (sendStarted?.isCompleted == false) sendStarted!.complete();
          await holdSend?.future;
        }
        if (actor.id == failingSender && sendStatus != null) {
          throw OnlineServiceException(
            sendStatus!,
            'Simulated server rejection',
          );
        }
        final found = messages.where((m) => m['id'] == d['id']).firstOrNull;
        if (found != null) {
          return {
            'sequence': found['sequence'],
            'receivedAt': found['receivedAt'],
          };
        }
        final row = <String, dynamic>{
          ...d,
          'from': actor.id,
          if (d['mentions'] != null)
            'mentionRecipients': List<String>.from(d['mentions']['users']),
          'certificate': actor.certificate,
          'sequence': messages.length + 1,
          'receivedAt': DateTime.now().millisecondsSinceEpoch + 12345,
          if (d['action'] != null)
            'targetAuthor': messages.firstWhere(
              (m) => m['id'] == d['target'],
            )['from'],
        };
        messages.add(row);
        receipts[d['id']] = {
          'server': server,
          'channel': channel,
          'id': d['id'],
          'version': 0,
          'recipients': people.map((p) => p.id).toList(),
          'delivered': <String, dynamic>{},
          'read': <String, dynamic>{},
        };
        if (loseAcceptance) {
          loseAcceptance = false;
          deniedSender = actor.id;
          hiddenHistory = actor.id;
          version++;
          throw OnlineServiceException(503, 'Lost acceptance response');
        }
        return {'sequence': row['sequence'], 'receivedAt': row['receivedAt']};
      case 'messages':
        final rows = messages
            .where(
              (m) =>
                  actor.id != hiddenHistory &&
                  m['sequence'] > d['after'] &&
                  (m['envelopes'] as Map).containsKey(actor.id),
            )
            .take(32)
            .toList();
        return {
          'messages': [
            for (final m in rows)
              {
                'id': m['id'],
                'from': m['from'],
                'name': 'Member',
                'certificate': m['certificate'],
                'sequence': m['sequence'],
                if (m['mentions'] != null) ...{
                  'mentions': m['mentions'],
                  'mentionRecipients': m['mentionRecipients'],
                },
                if (m['attachment'] != null) ...{
                  'attachment': m['attachment'],
                  'voice': m['voice'],
                },
                'receivedAt': m['receivedAt'],
                'envelope': m['envelopes'][actor.id],
                if (m['action'] != null) ...{
                  'action': m['action'],
                  'target': m['target'],
                  'targetAuthor': m['targetAuthor'],
                },
              },
          ],
          'cursor': rows.isEmpty ? d['after'] : rows.last['sequence'],
          'more': false,
        };
      case 'ack':
        ackCalls++;
        for (final id in d['ids']) {
          final r = receipts[id]!;
          final delivered = r['delivered'] as Map, read = r['read'] as Map;
          final changed =
              !delivered.containsKey(actor.id) ||
              d['read'] == true && !read.containsKey(actor.id);
          delivered.putIfAbsent(
            actor.id,
            () => DateTime.now().millisecondsSinceEpoch,
          );
          if (d['read'] == true) {
            read.putIfAbsent(
              actor.id,
              () => DateTime.now().millisecondsSinceEpoch,
            );
          }
          if (changed) r['version'] = ++receiptVersion;
        }
        return {'ok': true};
      case 'receipt-updates':
        final rows = receipts.values
            .where((r) => r['version'] > d['after'])
            .toList();
        return {
          'receipts': jsonDecode(jsonEncode(rows)),
          'cursor': rows.isEmpty ? d['after'] : receiptVersion,
          'more': false,
        };
      default:
        throw StateError('Unexpected operation ${d['op']}');
    }
  }
}

class _Directory extends OnlineDirectory {
  final _Network network;
  _Directory(DeviceIdentity who, this.network)
    : super(who, 'wss://community.example');
  @override
  Future<Map<String, dynamic>> call(String action, Map<String, dynamic> data) {
    if (action.startsWith('file-')) return _file(action, data);
    if (action != 'community') throw StateError('Unexpected route');
    return network.call(identity, data);
  }

  Future<Map<String, dynamic>> _file(
    String action,
    Map<String, dynamic> data,
  ) async {
    if (action == 'file-open') {
      final file = network.files.putIfAbsent(
        data['id'],
        () => {
          'owner': identity.id,
          'next': 0,
          'complete': false,
          'scope': data['community'],
          'chunks': <int, String>{},
        },
      );
      return {'next': file['next'], 'complete': file['complete']};
    }
    final file = network.files[data['id']];
    if (file == null) {
      throw OnlineServiceException(404, 'Attachment unavailable');
    }
    if (action == 'file-put') {
      await network.holdUpload?.future;
      (file['chunks'] as Map)[data['index']] = data['data'];
      file['next'] = data['index'] + 1;
      return {'next': file['next']};
    }
    if (action == 'file-commit') {
      file['complete'] = true;
      return {'ok': true};
    }
    if (action == 'file-cancel') {
      network.files.remove(data['id']);
      return {'ok': true};
    }
    if (action == 'file-get') {
      return {'index': data['index'], 'data': file['chunks'][data['index']]};
    }
    throw StateError('Unexpected file operation');
  }
}

void main() {
  test(
    'Encrypted server GIF survives recipient absence, restart and repeated sync',
    () async {
      final alice = DeviceIdentity.generate(), bob = DeviceIdentity.generate();
      final network = _Network([alice, bob]);
      final a = _CommunityStore(), b = _CommunityStore();
      final da = _Directory(alice, network), db = _Directory(bob, network);
      final errors = <Object>[];
      final ca = CommunityClient(
        a,
        alice,
        service: () => da,
        changed: () {},
        received: (_) {},
        report: errors.add,
      );
      final cb = CommunityClient(
        b,
        bob,
        service: () => db,
        changed: () {},
        received: (_) {},
        report: errors.add,
      );
      final gif = GifBookmark(
        '123',
        'A wave for the server',
        'https://klipy.com/gifs/wave',
      );
      try {
        await ca.open();
        await ca.saveDraft(network.channel, 'Keep this unfinished message');
        await ca.sendText(network.server, network.channel, '', gif: gif);
        final outgoing = a.messages.single;
        final originalTime = outgoing.timestamp;
        expect(ChatMessage.fromJson(outgoing.toJson()).gif!.sameAs(gif), true);
        expect(ca.draft(network.channel), 'Keep this unfinished message');
        await ca.sync();
        expect(jsonEncode(network.messages), isNot(contains(gif.page)));
        expect(jsonEncode(network.messages), isNot(contains(gif.title)));
        // Recipient has not opened while the sender durably stores its GIF.
        await ca.close();
        await cb.open();
        expect(b.messages.single.gif!.sameAs(gif), true);
        expect(
          b.messages.single.text,
          gif.page,
        ); // Older clients retain this link.
        expect(b.messages.single.timestamp, originalTime);
        expect(cb.unread(network.channel), 1);
        await cb.sync();
        expect(b.messages, hasLength(1));
        expect(errors, isEmpty);
      } finally {
        await ca.close();
        await cb.close();
        da.close();
        db.close();
      }
    },
  );
  test(
    'Signed server GIF metadata still rejects untrusted media destinations',
    () async {
      final alice = DeviceIdentity.generate(), bob = DeviceIdentity.generate();
      final network = _Network([alice, bob]), store = _CommunityStore();
      final da = _Directory(alice, network), db = _Directory(bob, network);
      final errors = <Object>[];
      final receiver = CommunityClient(
        store,
        bob,
        service: () => db,
        changed: () {},
        received: (_) {},
        report: errors.add,
      );
      try {
        final message = randomId();
        final sealed = await MailboxCrypto.seal(alice, bob.certificate, {
          'id': message,
          'kind': 'community-text',
          'server': network.server,
          'channel': network.channel,
          'text': 'A GIF',
          'time': DateTime.now().millisecondsSinceEpoch,
          'gif': {
            'id': '123',
            'title': 'Bad destination',
            'page': 'https://localhost/private',
          },
        });
        await da.call('community', {
          'op': 'send',
          'server': network.server,
          'channel': network.channel,
          'id': message,
          'revision': 1,
          'envelopes': {bob.id: sealed},
        });
        await receiver.open();
        expect(store.messages, isEmpty);
        expect(errors.whereType<FormatException>(), isNotEmpty);
      } finally {
        await receiver.close();
        da.close();
        db.close();
      }
    },
  );
  test(
    'offline community attachment cancellation persists and never uploads on reconnect',
    () async {
      final folder = await Directory.systemTemp.createTemp(
        'community-cancel-test-',
      );
      final alice = DeviceIdentity.generate(), bob = DeviceIdentity.generate();
      final network = _Network([alice, bob]), store = _CommunityStore();
      final directory = _Directory(alice, network);
      var online = true;
      final transfers = FileTransfers(
        directory,
        root: () async => Directory('${folder.path}/encrypted'),
      );
      final client = CommunityClient(
        store,
        alice,
        service: () => online ? directory : null,
        changed: () {},
        received: (_) {},
        report: (_) {},
        transfers: () => transfers,
      );
      try {
        await client.open();
        online = false;
        final source = await File(
          '${folder.path}/Voice note.m4a',
        ).writeAsBytes([1, 2, 3]);
        final file = await FileTransfers.stage(
          source,
          root: () async => Directory('${folder.path}/encrypted'),
        );
        await client.sendText(network.server, network.channel, '', file: file);
        final message = store.messages.single;
        store.failNext = true;
        await expectLater(client.cancelUpload(message), throwsStateError);
        expect(message.filePaused, isFalse);
        expect(client.map('pending'), contains(message.id));
        await client.cancelUpload(message);
        expect(message.delivery, Delivery.declined);
        expect(client.map('pending'), isEmpty);
        final cache = SocialState.fromJson(
          jsonDecode(jsonEncode(store.social.toJson())),
        );
        expect(cache.communities['cancellations'], contains(file.id));
        online = true;
        await client.sync();
        await Future<void>.delayed(const Duration(milliseconds: 25));
        await client.sync();
        expect(network.messages, isEmpty);
        expect(network.files, isEmpty);
        expect(message.delivery, Delivery.declined);
      } finally {
        await client.close();
        transfers.close();
        directory.close();
        if (!folder.absolute.path.startsWith(
          '${Directory.systemTemp.absolute.path}${Platform.pathSeparator}',
        )) {
          throw StateError('Unexpected test directory');
        }
        await folder.delete(recursive: true);
      }
    },
  );
  test(
    'REAL AES/JWS/JWE community media survives absent recipient; a stalled upload cannot block incoming text',
    () async {
      final folder = await Directory.systemTemp.createTemp(
        'community-media-test-',
      );
      final alice = DeviceIdentity.generate(), bob = DeviceIdentity.generate();
      final network = _Network([alice, bob]);
      final a = _CommunityStore(), b = _CommunityStore();
      final da = _Directory(alice, network), db = _Directory(bob, network);
      final sender = Directory('${folder.path}/sender'),
          receiver = Directory('${folder.path}/receiver');
      final outgoing = FileTransfers(da, root: () async => sender);
      final incoming = FileTransfers(db, root: () async => receiver);
      final errors = <Object>[];
      final ca = CommunityClient(
        a,
        alice,
        service: () => da,
        changed: () {},
        received: (_) {},
        report: errors.add,
        transfers: () => outgoing,
      );
      final cb = CommunityClient(
        b,
        bob,
        service: () => db,
        changed: () {},
        received: (_) {},
        report: errors.add,
        transfers: () => incoming,
      );
      try {
        await ca.open();
        await cb.open();
        final pixels = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
        );
        final source = await File(
          '${folder.path}/Picture.png',
        ).writeAsBytes(pixels);
        final file = await FileTransfers.stage(
          source,
          root: () async => sender,
        );
        network.holdUpload = Completer<void>();
        await ca.sendText(
          network.server,
          network.channel,
          'Photo caption',
          file: file,
        );
        await ca.sync();
        expect(a.messages.single.fileUploaded, isFalse);
        await cb.sendText(
          network.server,
          network.channel,
          'Text during upload',
        );
        await cb.sync();
        await ca.sync();
        expect(a.messages.last.text, 'Text during upload');
        expect(b.messages.every((m) => m.file == null), isTrue);
        network.holdUpload!.complete();
        final until = DateTime.now().add(const Duration(seconds: 10));
        while (!a.messages.first.mailboxUploaded &&
            DateTime.now().isBefore(until)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await ca.sync();
        }
        expect(a.messages.first.fileUploaded, isTrue);
        expect(a.messages.first.delivery, Delivery.sent);
        await cb.sync();
        final photo = b.messages.singleWhere((m) => m.file != null);
        expect(photo.file!.fingerprint, file.fingerprint);
        expect(photo.timestamp, a.messages.first.timestamp);
        expect(await incoming.imagePreview(photo.file!), orderedEquals(pixels));
        expect(
          await receiver.exists(),
          isFalse,
          reason: 'Viewing a received photo does not cache it on disk',
        );
        expect(jsonEncode(network.messages), isNot(contains(file.key)));
        expect(jsonEncode(network.messages), isNot(contains('Photo caption')));
        final persisted = SocialState.fromJson(
          jsonDecode(jsonEncode(b.social.toJson())),
        );
        expect(persisted.communities['servers'], isNotEmpty);
        for (final field in [
          'settings',
          'controls',
          'failedControls',
          'failures',
          'cancellations',
          'receipts',
        ]) {
          cb.map(field);
        }
        cb.state['receiptVersion'] = 0;
        cb.state['receiptCursor'] = 0;
        expect(cb.state.length, greaterThan(12));
        expect(
          SocialState.fromJson(
            jsonDecode(jsonEncode(b.social.toJson())),
          ).communities.length,
          cb.state.length,
        );
        final malformed =
            jsonDecode(jsonEncode(b.social.toJson())) as Map<String, dynamic>;
        malformed['communities']['servers'][network
                .server]['roles']['everyone']['color'] =
            'not-a-color';
        expect(() => SocialState.fromJson(malformed), throwsFormatException);
        expect(errors, isEmpty);
      } finally {
        if (network.holdUpload?.isCompleted == false) {
          network.holdUpload!.complete();
        }
        await ca.close();
        await cb.close();
        outgoing.close();
        incoming.close();
        da.close();
        db.close();
        if (!folder.absolute.path.startsWith(
          '${Directory.systemTemp.absolute.path}${Platform.pathSeparator}',
        )) {
          throw StateError('Unexpected test directory');
        }
        await folder.delete(recursive: true);
      }
    },
  );
  test(
    'REAL encrypted community reactions, edits, pins and deletion survive absent peers, replay and failed saves',
    () async {
      final alice = DeviceIdentity.generate(), bob = DeviceIdentity.generate();
      final network = _Network([alice, bob]),
          a = _CommunityStore(),
          b = _CommunityStore();
      final da = _Directory(alice, network), db = _Directory(bob, network);
      final errors = <Object>[], arrivals = <ChatMessage>[];
      final ca = CommunityClient(
        a,
        alice,
        service: () => da,
        changed: () {},
        received: (_) {},
        report: errors.add,
      );
      final cb = CommunityClient(
        b,
        bob,
        service: () => db,
        changed: () {},
        received: arrivals.add,
        report: errors.add,
      );
      try {
        await ca.open();
        await ca.sendText(
          network.server,
          network.channel,
          'Original private text',
        );
        await ca.sync();
        await cb.open();
        final original = a.messages.single,
            timestamp = a.messages.single.timestamp;
        expect(original.communityServerId, network.server);
        expect(MessageIndex(b, bob.id).conversations, isEmpty);
        await expectLater(
          cb.changeMessage(
            b.messages.single,
            MutationKind.edit,
            text: 'Forged edit',
          ),
          throwsStateError,
        );
        await cb.changeMessage(
          b.messages.single,
          MutationKind.reaction,
          emoji: '👍',
          active: true,
        );
        await cb.sync();
        await ca.sync();
        expect(original.reactions['👍'], {bob.id});
        expect(b.messages.single.reactions['👍'], {bob.id});
        expect(cb.unread(network.channel), 1);
        await ca.changeMessage(
          original,
          MutationKind.edit,
          text: 'Changed text',
        );
        await ca.sync();
        await cb.sync();
        expect(b.messages.single.text, 'Changed text');
        expect(b.messages.single.timestamp, timestamp);
        await expectLater(
          cb.changeMessage(b.messages.single, MutationKind.pin, active: true),
          throwsStateError,
        );
        await ca.changeMessage(original, MutationKind.pin, active: true);
        await ca.sync();
        await cb.sync();
        expect(b.messages.single.pinnedBy, alice.id);
        await ca.changeMessage(
          original,
          MutationKind.edit,
          text: 'Save this safely',
        );
        await ca.sync();
        b.failNext = true;
        await expectLater(cb.sync(), throwsStateError);
        expect(b.messages.single.text, 'Changed text');
        await cb.sync();
        expect(b.messages.single.text, 'Save this safely');
        expect(
          jsonEncode(network.messages),
          isNot(contains('Save this safely')),
        );
        await ca.changeMessage(original, MutationKind.delete);
        await ca.sync();
        await cb.sync();
        expect(b.messages.single.deletedAt, isNotNull);
        expect(b.messages.single.text, '');
        expect(b.messages.single.reactions, isEmpty);
        expect(b.messages.single.pinnedAt, isNull);
        expect(cb.unread(network.channel), 0);
        expect(arrivals, hasLength(1));
        cb.map('cursors')[network.channel] = 0;
        await cb.sync();
        expect(b.messages, hasLength(1));
        expect(b.messages.single.text, '');
        expect(b.messages.single.timestamp, timestamp);
        expect(errors, isEmpty);
      } finally {
        await ca.close();
        await cb.close();
        da.close();
        db.close();
      }
    },
  );

  test(
    'community mutations and DM indexes stay separate when conversation identifiers collide',
    () async {
      final alice = DeviceIdentity.generate(), bob = DeviceIdentity.generate();
      final network = _Network([alice, bob]), store = _CommunityStore();
      final directory = _Directory(alice, network);
      final client = CommunityClient(
        store,
        alice,
        service: () => directory,
        changed: () {},
        received: (_) {},
        report: (_) {},
      );
      try {
        await client.open();
        await client.sendText(
          network.server,
          network.channel,
          'Community text',
        );
        await client.sync();
        final message = store.messages.single;
        final private = ChatMessage(
          id: message.id,
          peerId: bob.id,
          senderId: alice.id,
          groupId: network.channel,
          text: 'A separate private conversation',
          timestamp: message.timestamp,
        );
        store.messages.add(private);
        await client.changeMessage(
          message,
          MutationKind.edit,
          text: 'Edited community text',
        );
        await client.sync();
        expect(message.text, 'Edited community text');
        expect(private.text, 'A separate private conversation');
        expect(MessageIndex(store, alice.id).conversations[network.channel], [
          private,
        ]);
      } finally {
        await client.close();
        directory.close();
      }
    },
  );

  test(
    'community unread markers and drafts cannot mark or clear a private group with the same id',
    () async {
      final alice = DeviceIdentity.generate(), bob = DeviceIdentity.generate();
      final network = _Network([alice, bob]);
      final a = _CommunityStore(), b = _CommunityStore();
      final da = _Directory(alice, network), db = _Directory(bob, network);
      final ca = CommunityClient(
        a,
        alice,
        service: () => da,
        changed: () {},
        received: (_) {},
        report: (_) {},
      );
      final cb = CommunityClient(
        b,
        bob,
        service: () => db,
        changed: () {},
        received: (_) {},
        report: (_) {},
      );
      try {
        b.groups[network.channel] = ChatGroup(
          network.channel,
          bob.id,
          'Private group',
          [alice.id, bob.id],
        );
        b.social.drafts[network.channel] = 'Private draft';
        b.social.readOrder[network.channel] = 999999;
        b.messages.add(
          ChatMessage(
            id: randomId(),
            peerId: alice.id,
            senderId: alice.id,
            text: 'Private history',
            groupId: network.channel,
            timestamp: 1770000000000,
            timelineOrder: 100,
          ),
        );
        await ca.open();
        await ca.sendText(network.server, network.channel, 'Community history');
        await ca.sync();
        await cb.open();
        expect(cb.unread(network.channel), 1);
        expect(cb.draft(network.channel), isEmpty);
        await cb.saveDraft(network.channel, 'Community draft');
        expect(b.social.drafts[network.channel], 'Private draft');
        expect(cb.draft(network.channel), 'Community draft');
        b.failNext = true;
        await expectLater(cb.saveDraft(network.channel, ''), throwsStateError);
        expect(cb.draft(network.channel), 'Community draft');
        await cb.saveDraft(network.channel, '');
        expect(cb.draft(network.channel), isEmpty);
        expect(b.social.drafts[network.channel], 'Private draft');
        await cb.markRead(network.channel);
        await cb.sync();
        expect(cb.unread(network.channel), 0);
        expect(b.social.readOrder[network.channel], 999999);
        expect(b.social.readOrder[cb.conversationKey(network.channel)], 101);
        expect(network.receipts.values.single['read'], contains(bob.id));
      } finally {
        await ca.close();
        await cb.close();
        da.close();
        db.close();
      }
    },
  );

  test(
    'revoked queued sends keep their text, fail honestly and require an explicit retry',
    () async {
      final alice = DeviceIdentity.generate(), bob = DeviceIdentity.generate();
      final network = _Network([alice, bob]), store = _CommunityStore();
      final directory = _Directory(alice, network);
      var online = true;
      final client = CommunityClient(
        store,
        alice,
        service: () => online ? directory : null,
        changed: () {},
        received: (_) {},
        report: (_) {},
      );
      try {
        await client.open();
        online = false;
        await client.sendText(
          network.server,
          network.channel,
          'Keep this unsent draft',
        );
        final message = store.messages.single;
        network.deniedSender = alice.id;
        network.version++;
        online = true;
        await client.sync();
        expect(message.delivery, Delivery.failed);
        expect(message.text, 'Keep this unsent draft');
        expect(client.map('pending'), isEmpty);
        expect(client.map('failures').containsKey(message.id), isTrue);
        await expectLater(client.retryMessage(message), throwsStateError);
        network.deniedSender = null;
        network.version++;
        await client.sync();
        expect(network.messages, isEmpty);
        await client.retryMessage(message);
        await client.sync();
        expect(network.messages.length, 1);
        expect(message.delivery, Delivery.sent);
        expect(client.map('failures'), isEmpty);
      } finally {
        await client.close();
        directory.close();
      }
    },
  );

  test(
    'Lost acceptance survives a permission change and an unavailable proof lookup without false failure or duplicate sends',
    () async {
      final alice = DeviceIdentity.generate(), bob = DeviceIdentity.generate();
      final network = _Network([alice, bob]), store = _CommunityStore();
      final directory = _Directory(alice, network);
      final client = CommunityClient(
        store,
        alice,
        service: () => directory,
        changed: () {},
        received: (_) {},
        report: (_) {},
      );
      try {
        await client.open();
        network.loseAcceptance = true;
        network.acceptanceOffline = true;
        await client.sendText(
          network.server,
          network.channel,
          'Saved before the connection dropped',
        );
        await client.sync();
        final message = store.messages.single;
        final time = message.timestamp;
        await client.sync();
        expect(message.delivery, Delivery.pending);
        expect(client.map('pending'), hasLength(1));
        network.acceptanceOffline = false;
        await client.sync();
        expect(message.delivery, Delivery.sent);
        expect(message.mailboxUploaded, isTrue);
        expect(message.timestamp, time);
        expect(message.serverSequence, 1);
        expect(client.map('pending'), isEmpty);
        expect(network.messages, hasLength(1));
      } finally {
        await client.close();
        directory.close();
      }
    },
  );

  test(
    'A blocked outgoing request cannot delay receiving and acknowledging a waiting encrypted message',
    () async {
      final alice = DeviceIdentity.generate(), bob = DeviceIdentity.generate();
      final network = _Network([alice, bob]),
          a = _CommunityStore(),
          b = _CommunityStore();
      final da = _Directory(alice, network), db = _Directory(bob, network);
      final arrivals = <ChatMessage>[];
      final ca = CommunityClient(
        a,
        alice,
        service: () => da,
        changed: () {},
        received: arrivals.add,
        report: (_) {},
      );
      final cb = CommunityClient(
        b,
        bob,
        service: () => db,
        changed: () {},
        received: (_) {},
        report: (_) {},
      );
      try {
        await ca.open();
        await cb.open();
        await cb.sendText(
          network.server,
          network.channel,
          'Arrive before the slow send',
        );
        await cb.sync();
        network.holdSender = alice.id;
        network.holdSend = Completer<void>();
        network.sendStarted = Completer<void>();
        await ca.sendText(
          network.server,
          network.channel,
          'Slow outgoing request',
        );
        final pending = ca.sync();
        await network.sendStarted!.future.timeout(const Duration(seconds: 5));
        expect(arrivals.single.text, 'Arrive before the slow send');
        expect(
          network.receipts[b.messages.first.id]!['delivered'],
          contains(alice.id),
        );
        expect(
          a.messages.singleWhere((m) => m.senderId == alice.id).delivery,
          Delivery.pending,
        );
        await cb.sendText(
          network.server,
          network.channel,
          'Arrive after the send is already stalled',
        );
        await cb.sync();
        final laterRefresh = ca.sync();
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (arrivals.length < 2 && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(arrivals.last.text, 'Arrive after the send is already stalled');
        expect(
          network.receipts[b.messages.last.id]!['delivered'],
          contains(alice.id),
        );
        network.holdSend!.complete();
        await Future.wait([pending, laterRefresh]);
        expect(
          a.messages.singleWhere((m) => m.senderId == alice.id).delivery,
          Delivery.sent,
        );
      } finally {
        if (network.holdSend?.isCompleted == false) {
          network.holdSend!.complete();
        }
        await ca.close();
        await cb.close();
        da.close();
        db.close();
      }
    },
  );

  for (final status in [403, 429]) {
    test(
      'outgoing $status cannot block incoming encrypted messages or acknowledgements',
      () async {
        final alice = DeviceIdentity.generate(),
            bob = DeviceIdentity.generate();
        final network = _Network([alice, bob]),
            a = _CommunityStore(),
            b = _CommunityStore();
        final da = _Directory(alice, network), db = _Directory(bob, network);
        final ca = CommunityClient(
          a,
          alice,
          service: () => da,
          changed: () {},
          received: (_) {},
          report: (_) {},
        );
        final cb = CommunityClient(
          b,
          bob,
          service: () => db,
          changed: () {},
          received: (_) {},
          report: (_) {},
        );
        try {
          await ca.open();
          await cb.open();
          await cb.sendText(
            network.server,
            network.channel,
            'Incoming while your send is blocked',
          );
          await cb.sync();
          network.failingSender = alice.id;
          network.sendStatus = status;
          await ca.sendText(
            network.server,
            network.channel,
            'Temporarily blocked outgoing',
          );
          await ca.sync();
          expect(
            a.messages.where((m) => m.senderId == bob.id).single.text,
            'Incoming while your send is blocked',
          );
          expect(network.ackCalls, greaterThan(0));
          expect(
            a.messages.where((m) => m.senderId == alice.id).single.delivery,
            status == 403 ? Delivery.failed : Delivery.pending,
          );
          if (status == 429) expect(ca.map('pending'), hasLength(1));
        } finally {
          await ca.close();
          await cb.close();
          da.close();
          db.close();
        }
      },
    );
  }

  test(
    'REAL JWS/JWE community messages survive absent recipients and restart; original times, durable receipts, read privacy, unread counts and disk failures stay honest',
    () async {
      final alice = DeviceIdentity.generate(), bob = DeviceIdentity.generate();
      final network = _Network([alice, bob]),
          a = _CommunityStore(),
          b = _CommunityStore();
      final da = _Directory(alice, network),
          db = _Directory(bob, network),
          errors = <Object>[];
      final arrivals = <ChatMessage>[];
      final ca = CommunityClient(
        a,
        alice,
        service: () => da,
        changed: () {},
        received: (_) {},
        report: errors.add,
      );
      CommunityClient receiver(_CommunityStore store) => CommunityClient(
        store,
        bob,
        service: () => db,
        changed: () {},
        received: arrivals.add,
        report: errors.add,
      );
      var cb = receiver(b);
      try {
        await ca.open();
        a.social.drafts[network.channel] = 'Encrypted while Bob is away';
        a.failNext = true;
        await expectLater(
          ca.sendText(
            network.server,
            network.channel,
            a.social.drafts[network.channel]!,
            clearDraft: true,
          ),
          throwsStateError,
        );
        expect(a.messages, isEmpty);
        expect(ca.map('pending'), isEmpty);
        expect(a.social.drafts[network.channel], 'Encrypted while Bob is away');
        await ca.sendText(
          network.server,
          network.channel,
          'Encrypted while Bob is away',
          clearDraft: true,
        );
        expect(a.social.drafts.containsKey(network.channel), false);
        await ca.sync();
        final original = a.messages.single;
        expect(original.delivery, Delivery.sent);
        expect(jsonEncode(network.messages), isNot(contains(original.text)));
        expect(
          network.receipts[original.id]!['delivered'],
          isNot(contains(bob.id)),
        );
        await cb.open();
        expect(b.messages.single.text, original.text);
        expect(b.messages.single.timestamp, original.timestamp);
        expect(b.messages.single.receivedAt, isNot(original.timestamp));
        expect(cb.unread(network.channel), 1);
        await ca.sync();
        expect(original.delivery, Delivery.delivered);
        expect(original.seenAt, isNull);
        await cb.markRead(network.channel);
        await cb.sync();
        await ca.sync();
        expect(original.seenAt, isNotNull);
        expect(cb.unread(network.channel), 0);
        final saves = b.saves;
        await cb.markRead(network.channel);
        expect(b.saves, saves);
        await cb.close();
        final restarted = _CommunityStore()
          ..social = SocialState.fromJson(
            jsonDecode(jsonEncode(b.social.toJson())),
          );
        restarted.messages.addAll(
          b.messages.map(
            (m) => ChatMessage.fromJson(jsonDecode(jsonEncode(m.toJson()))),
          ),
        );
        cb = receiver(restarted);
        await cb.open();
        expect(cb.unread(network.channel), 0);
        expect(arrivals.length, 1);
        await ca.sendText(
          network.server,
          network.channel,
          'Never acknowledge a failed save',
        );
        await ca.sync();
        final next = a.messages.last;
        restarted.failNext = true;
        await expectLater(cb.sync(), throwsStateError);
        expect(restarted.messages.length, 1);
        expect(
          network.receipts[next.id]!['delivered'],
          isNot(contains(bob.id)),
        );
        await cb.sync();
        expect(restarted.messages.length, 2);
        expect(cb.unread(network.channel), 1);
        final count = arrivals.length;
        cb.map('cursors')[network.channel] = 0;
        await cb.sync();
        expect(restarted.messages.length, 2);
        expect(arrivals.length, count);
        expect(cb.unread(network.channel), 1);
        restarted.social.readReceipts = false;
        await cb.markRead(network.channel);
        await cb.sync();
        await ca.sync();
        expect(next.delivery, Delivery.delivered);
        expect(next.seenAt, isNull);
        expect(cb.unread(network.channel), 0);
        expect(errors, isEmpty);
      } finally {
        await ca.close();
        await cb.close();
        da.close();
        db.close();
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
  test(
    'Three encrypted clients keep partial reads honest and mention badges deduplicated',
    () async {
      final people = List.generate(3, (_) => DeviceIdentity.generate());
      final network = _Network(people)..supportsMentions = true;
      final stores = List.generate(3, (_) => _CommunityStore());
      final directories = [for (final p in people) _Directory(p, network)];
      final errors = <Object>[];
      final clients = [
        for (var i = 0; i < 3; i++)
          CommunityClient(
            stores[i],
            people[i],
            service: () => directories[i],
            changed: () {},
            received: (_) {},
            report: errors.add,
          ),
      ];
      try {
        for (final c in clients) {
          await c.open();
        }
        await clients[0].sendText(
          network.server,
          network.channel,
          '<@${people[1].id}> Example ping',
        );
        await clients[0].sync();
        await clients[1].sync();
        expect(stores[1].messages.single.mentions, {people[1].id});
        expect(clients[1].mentionCounts()[network.server], 1);
        await clients[1].sync();
        expect(clients[1].mentionCounts()[network.server], 1);
        await clients[1].markRead(network.channel);
        await clients[1].sync();
        await clients[0].sync();
        expect(
          stores[0].messages.single.seenAt,
          isNull,
          reason: 'The other original recipient has not read it.',
        );
        expect(clients[1].mentionCounts()[network.server] ?? 0, 0);
        await clients[2].sync();
        await clients[2].markRead(network.channel);
        await clients[2].sync();
        await clients[0].sync();
        expect(stores[0].messages.single.seenAt, isNotNull);
        expect(errors, isEmpty);
      } finally {
        for (final c in clients) {
          await c.close();
        }
        for (final d in directories) {
          d.close();
        }
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
  test(
    'Intentional repeated text queues as separate messages even with a legacy duplicate rule; retries stay idempotent',
    () async {
      final people = List.generate(2, (_) => DeviceIdentity.generate());
      final network = _Network(people)
        ..safety = {'duplicates': true, 'mentions': 10, 'links': 8};
      final senderStore = _CommunityStore(), recipientStore = _CommunityStore();
      final senderDirectory = _Directory(people[1], network),
          recipientDirectory = _Directory(people[0], network);
      final errors = <Object>[];
      final sender = CommunityClient(
        senderStore,
        people[1],
        service: () => senderDirectory,
        changed: () {},
        received: (_) {},
        report: errors.add,
      );
      final recipient = CommunityClient(
        recipientStore,
        people[0],
        service: () => recipientDirectory,
        changed: () {},
        received: (_) {},
        report: errors.add,
      );
      try {
        await sender.open();
        for (var i = 0; i < 3; i++) {
          await sender.sendText(network.server, network.channel, 'hello');
        }
        expect(senderStore.messages, hasLength(3));
        expect(senderStore.messages.map((m) => m.id).toSet(), hasLength(3));
        final times = {for (final m in senderStore.messages) m.id: m.timestamp};
        await sender.sync();
        await recipient.open();
        await recipient.sync();
        await sender.sync();
        expect(recipientStore.messages.map((m) => m.text).toList(), [
          'hello',
          'hello',
          'hello',
        ]);
        for (final m in recipientStore.messages) {
          expect(m.timestamp, times[m.id]);
        }
        await sender.sync();
        await recipient.sync();
        expect(network.messages, hasLength(3));
        expect(recipientStore.messages, hasLength(3));
        expect(errors, isEmpty);
      } finally {
        await sender.close();
        await recipient.close();
        senderDirectory.close();
        recipientDirectory.close();
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
