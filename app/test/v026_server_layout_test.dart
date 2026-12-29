import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/server_layout.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/platform/community_client.dart';

class _Store extends MemoryChatStore {
  bool fail = false;
  @override
  Future<void> save() async {
    if (fail) {
      (social.communities['settings'] as Map)['muted'] = [
        'simulated-other-change',
      ];
      throw StateError('Disk full');
    }
  }
}

void main() {
  const a = 'aaaaaaaaaaaaaaaaaaaaaaaa',
      b = 'bbbbbbbbbbbbbbbbbbbbbbbb',
      d = 'dddddddddddddddddddddddd',
      folder = 'ffffffffffffffffffffffff';
  test(
    'Server folders persist ordering and collapse without changing membership',
    () {
      final layout = ServerLayout(
        order: [a, b, d],
      ).folder(folder, 'Friends').move(b, folder: folder).move(a, before: d);
      expect(layout.order, [a, d, b]);
      expect(layout.folderFor(b), folder);
      final restored = ServerLayout.fromJson(
        jsonDecode(
          jsonEncode(
            layout.folder(folder, 'Friends', collapsed: true).toJson(),
          ),
        ),
      );
      expect(restored.folders[folder]!.collapsed, isTrue);
      expect(restored.removeFolder(folder).order, layout.order);
      expect(restored.removeFolder(folder).folderFor(b), isNull);
      expect(restored.move(a, before: a).order, restored.order);
      expect(restored.synchronize([a, d]).order, [a, d]);
      expect(restored.synchronize([a, d]).folders[folder]!.servers, isEmpty);
    },
  );
  test(
    'Folder metadata rejects duplicated, invalid and unknown server IDs',
    () {
      expect(() => ServerLayout(order: [a, a]), throwsFormatException);
      expect(
        () => ServerLayout(
          order: [a],
          folders: {
            folder: ServerFolder('Bad', [b]),
          },
        ),
        throwsFormatException,
      );
      expect(
        () => ServerLayout(order: [a]).folder(folder, '\u0000'),
        throwsFormatException,
      );
      expect(() => ServerLayout(order: [a]).move(b), throwsFormatException);
      expect(ServerLayout.fromJson(null).order, isEmpty);
    },
  );
  test(
    'Failed folder save preserves the old layout and independent settings',
    () async {
      final store = _Store(), identity = DeviceIdentity.generate();
      final client = CommunityClient(
        store,
        identity,
        service: () => null,
        changed: () {},
        received: (_) {},
        report: (_) {},
      );
      final original = ServerLayout(order: [a, b]);
      await client.saveLayout(original);
      store.fail = true;
      await expectLater(
        client.saveLayout(original.folder(folder, 'Friends')),
        throwsStateError,
      );
      expect(
        (store.social.communities['settings'] as Map)['layout'],
        original.toJson(),
      );
      expect((store.social.communities['settings'] as Map)['muted'], [
        'simulated-other-change',
      ]);
      await client.close();
    },
  );
  test(
    'One-pass activity index scopes unread state to server and current channel access',
    () async {
      final identity = DeviceIdentity.generate(),
          other = DeviceIdentity.generate(),
          store = MemoryChatStore();
      Map<String, dynamic> server(String id) => {
        'id': id,
        'owner': identity.id,
        'name': 'Test server',
        'description': '',
        'revision': 1,
        'rules': '',
        'rulesVersion': 1,
        'public': false,
        'permissions': ['view', 'history', 'send'],
        'members': {
          identity.id: {
            'roles': <String>[],
            'name': 'You',
            'nickname': '',
            'username': 'you',
          },
          other.id: {
            'roles': <String>[],
            'name': 'Friend',
            'nickname': '',
            'username': 'friend',
          },
        },
        'roles': {
          'everyone': {
            'id': 'everyone',
            'name': 'Everyone',
            'position': 0,
            'allow': ['view', 'history', 'send'],
            'deny': <String>[],
          },
        },
        'categories': <String, dynamic>{},
        'channels': {
          d: {
            'id': d,
            'name': 'chat',
            'type': 'text',
            'topic': '',
            'slowMode': 0,
            'position': 0,
            'overrides': <String, dynamic>{},
            'permissions': ['view', 'history', 'send'],
          },
        },
      };
      store.social.communities['servers'] = {a: server(a), b: server(b)};
      store.messages.addAll([
        ChatMessage(
          id: randomId(),
          peerId: identity.id,
          senderId: other.id,
          text: 'Correct',
          timestamp: 10,
          timelineOrder: 1,
          groupId: d,
          communityServerId: a,
        ),
        ChatMessage(
          id: randomId(),
          peerId: identity.id,
          senderId: identity.id,
          text: 'Own',
          timestamp: 20,
          timelineOrder: 2,
          groupId: d,
          communityServerId: a,
        ),
        ChatMessage(
          id: randomId(),
          peerId: identity.id,
          senderId: other.id,
          text: 'Deleted',
          timestamp: 30,
          timelineOrder: 3,
          groupId: d,
          communityServerId: a,
          deletedAt: 31,
        ),
        ChatMessage(
          id: randomId(),
          peerId: identity.id,
          senderId: other.id,
          text: 'Ambiguous legacy',
          timestamp: 40,
          timelineOrder: 4,
          groupId: d,
        ),
        ChatMessage(
          id: randomId(),
          peerId: identity.id,
          senderId: other.id,
          text: 'Other server',
          timestamp: 50,
          timelineOrder: 5,
          groupId: d,
          communityServerId: b,
        ),
      ]);
      final client = CommunityClient(
        store,
        identity,
        service: () => null,
        changed: () {},
        received: (_) {},
        report: (_) {},
      );
      final index = client.activityIndex();
      expect(index[a]![d], (messages: 2, unread: 1, latest: 20));
      expect(index[b]![d], (messages: 1, unread: 1, latest: 50));
      store.social.readOrder['community:$a:$d'] = 1;
      expect(client.activityIndex()[a]![d]!.unread, 0);
      await client.close();
    },
  );
}
