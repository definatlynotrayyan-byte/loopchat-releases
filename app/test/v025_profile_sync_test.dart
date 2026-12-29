import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/profile.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/platform/profile_sync.dart';
import 'package:loopchat/platform/online_directory.dart';

class ProfileDirectoryFixture extends OnlineDirectory {
  final Map<String, Map<String, dynamic>> profiles;
  ProfileDirectoryFixture(DeviceIdentity identity, this.profiles)
    : super(identity, 'wss://relay.example');
  @override
  Future<Map<String, dynamic>> call(
    String action,
    Map<String, dynamic> data,
  ) async {
    final key = action == 'profile-get'
        ? '${data['peer']}:${identity.id}'
        : '${identity.id}:${data['peer']}';
    if (action == 'profile-open') {
      final row = profiles.putIfAbsent(
        key,
        () => {...data, 'next': 0, 'parts': <String>[], 'complete': false},
      );
      return {'next': row['next'], 'complete': row['complete']};
    }
    final row = profiles[key];
    if (row == null) throw OnlineServiceException(404, 'No profile');
    if (action == 'profile-put') {
      (row['parts'] as List<String>).add(data['data']);
      row['next']++;
      return {'next': row['next']};
    }
    if (action == 'profile-commit') {
      row['complete'] = true;
      return {'ok': true};
    }
    if (action == 'profile-get') {
      if (data['index'] != null) {
        return {'data': (row['parts'] as List)[data['index']]};
      }
      return {
        for (final key in ['id', 'version', 'bytes', 'hash', 'next'])
          key: row[key],
      };
    }
    throw StateError('Unexpected profile operation');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'REAL signed/encrypted profile / SIMULATED durable backend: sender closed, exact avatar/banner/bio arrive without a live session or unread messages',
    () async {
      final temporary = await Directory.systemTemp.createTemp(
        'loopchat-profile-test-',
      );
      final alice = DeviceIdentity.generate(),
          bob = DeviceIdentity.generate(),
          a = MemoryChatStore(),
          b = MemoryChatStore();
      final profiles = <String, Map<String, dynamic>>{};
      a.friends[bob.id] = Friend(bob.id, 'Bob', bob.certificate);
      b.friends[alice.id] = Friend(alice.id, 'alice', alice.certificate);
      final gif = MediaAsset(
        'profile.gif',
        base64Decode(
          'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
        ),
      );
      a.profile = UserProfile(
        handle: 'alice',
        about: 'A real saved bio',
        avatar: gif,
        banner: gif,
      );
      a.profileName = 'Alice';
      a.privateNote = 'NEVER SHARE THIS';
      final sending = ProfileSync(
        a,
        alice,
        ProfileDirectoryFixture(alice, profiles),
        root: () async => temporary,
        changed: () {},
      );
      final receiving = ProfileSync(
        b,
        bob,
        ProfileDirectoryFixture(bob, profiles),
        root: () async => temporary,
        changed: () {},
      );
      try {
        await sending.sync();
        await sending.close();
        expect(jsonEncode(profiles), isNot(contains('A real saved bio')));
        expect(jsonEncode(profiles), isNot(contains('NEVER SHARE THIS')));
        await receiving.sync(peer: alice.id);
        final friend = b.friends[alice.id]!;
        expect(friend.name, 'Alice');
        expect(friend.profile.about, 'A real saved bio');
        expect(friend.profile.avatar!.bytes, gif.bytes);
        expect(friend.profile.banner!.bytes, gif.bytes);
        expect(b.messages, isEmpty);
        expect(b.social.readAt, isEmpty);
        final persisted = Friend.fromJson(
          jsonDecode(jsonEncode(friend.toJson())),
        );
        expect(
          persisted.profileSync['received'],
          friend.profileSync['received'],
        );
        final key = '${alice.id}:${bob.id}', row = profiles[key]!;
        row['version']++;
        final parts = row['parts'] as List<String>;
        parts[0] = parts[0].replaceRange(
          parts[0].length - 4,
          parts[0].length - 3,
          parts[0][parts[0].length - 4] == 'a' ? 'b' : 'a',
        );
        row['hash'] = sha256.convert(utf8.encode(parts.join())).toString();
        await expectLater(receiving.sync(peer: alice.id), throwsA(anything));
        expect(friend.profile.about, 'A real saved bio');
        expect(
          friend.profileSync['received'],
          persisted.profileSync['received'],
        );
      } finally {
        await receiving.close();
        if (!temporary.absolute.path.startsWith(
          Directory.systemTemp.absolute.path,
        )) {
          throw StateError('Unsafe cleanup');
        }
        await temporary.delete(recursive: true);
      }
    },
  );
}
