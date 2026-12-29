import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/platform/group_directory.dart';
import 'package:loopchat/platform/online_directory.dart';
import 'v0255_quality_test.dart' show proof;

class LegacyDirectory extends OnlineDirectory {
  int status = 404;
  bool allowPublish = false, deleted = false;
  final actions = <String>[];
  Map<String, dynamic>? signed;
  LegacyDirectory(DeviceIdentity identity)
    : super(identity, 'wss://relay.example');
  @override
  Future<Map<String, dynamic>> call(
    String action,
    Map<String, dynamic> data,
  ) async {
    actions.add(action);
    if (action == 'group-get') {
      if (deleted) throw OnlineServiceException(410, 'Group was deleted');
      if (signed == null) throw OnlineServiceException(status, 'Unavailable');
      return {
        'proof': signed,
        'certificates': {identity.id: identity.certificate},
      };
    }
    if (action == 'group-set') {
      if (!allowPublish && (data['members'] as List).length > 1) {
        throw OnlineServiceException(426, 'Older peer');
      }
      signed = await proof(identity, 'group-set', data);
      return {'proof': signed};
    }
    if (action == 'group-change' && data['action'] == 'delete') {
      expect(data['revision'], 2);
      deleted = true;
      return {'ok': true};
    }
    throw StateError('Unexpected action');
  }
}

void main() {
  late DeviceIdentity owner, peer;
  setUpAll(() {
    owner = DeviceIdentity.generate();
    peer = DeviceIdentity.generate();
  });
  test(
    'Missing legacy group is not an owner removal; corrupted owner roster repairs and history remains',
    () async {
      final store = MemoryChatStore(), id = randomId();
      final group = ChatGroup(id, owner.id, 'Boiz', [peer.id]);
      store.groups[id] = group;
      final api = LegacyDirectory(owner),
          directory = GroupDirectory(store, owner, api);
      try {
        await directory.ensureOwned();
        expect(group.ownerId, owner.id);
        expect(group.members, [owner.id, peer.id]);
        expect(
          group.authorityProof,
          isNull,
        ); // Older peer still needs migration.
        await expectLater(
          directory.load(id, force: true),
          throwsA(
            isA<OnlineServiceException>().having(
              (e) => e.status,
              'status',
              404,
            ),
          ),
        );
        expect(group.members, contains(owner.id));
        final reopened = ChatGroup.fromJson(group.toJson());
        expect(reopened.members, contains(owner.id));
      } finally {
        api.close();
      }
    },
  );
  test(
    'Ambiguous legacy 403 never erases ownership or grants a removed owner access',
    () async {
      final store = MemoryChatStore(),
          id = randomId(),
          api = LegacyDirectory(owner)..status = 403;
      final group = ChatGroup(id, owner.id, 'Boiz', [owner.id, peer.id]);
      store.groups[id] = group;
      final directory = GroupDirectory(store, owner, api);
      try {
        await expectLater(
          directory.load(id, force: true),
          throwsA(isA<OnlineServiceException>()),
        );
        expect(group.members, contains(owner.id));
        group.members.remove(owner.id);
        await directory.ensureOwned();
        expect(group.members, isNot(contains(owner.id)));
        expect(api.actions.where((s) => s == 'group-set'), isEmpty);
      } finally {
        api.close();
      }
    },
  );
  test(
    'Owner can retire an unpublished legacy group without upgrading every peer; deleted state persists and never republishes',
    () async {
      final store = MemoryChatStore(),
          id = randomId(),
          api = LegacyDirectory(owner);
      final group = ChatGroup(id, owner.id, 'Boiz', [owner.id, peer.id]);
      store.groups[id] = group;
      final directory = GroupDirectory(store, owner, api);
      try {
        await directory.change(id, 'delete');
        expect(api.deleted, isTrue);
        await expectLater(
          directory.load(id, force: true),
          throwsA(
            isA<OnlineServiceException>().having(
              (e) => e.status,
              'status',
              410,
            ),
          ),
        );
        expect(group.deleted, isTrue);
        expect(group.members, isNot(contains(owner.id)));
        final restored = ChatGroup.fromJson(group.toJson());
        expect(restored.deleted, isTrue);
        final count = api.actions.length;
        await directory.ensureOwned();
        expect(api.actions.length, count);
      } finally {
        api.close();
      }
    },
  );
  test(
    'Missing group cannot be retired by a member claiming owner controls locally',
    () async {
      final store = MemoryChatStore(),
          id = randomId(),
          api = LegacyDirectory(peer);
      store.groups[id] = ChatGroup(id, owner.id, 'Boiz', [owner.id, peer.id]);
      try {
        await expectLater(
          GroupDirectory(store, peer, api).change(id, 'delete'),
          throwsA(isA<OnlineServiceException>()),
        );
        expect(api.actions, ['group-get']);
        expect(api.deleted, isFalse);
      } finally {
        api.close();
      }
    },
  );
}
