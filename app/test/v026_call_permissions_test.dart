import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/communities.dart';

void main() {
  test(
    'Call moderation follows channel permission and role hierarchy, including owner protection',
    () {
      final owner = 'a' * 64,
          moderator = 'b' * 64,
          equal = 'c' * 64,
          member = 'd' * 64;
      final channel = 'v' * 24, role = 'r' * 24;
      final data = <String, dynamic>{
        'id': 's' * 24,
        'owner': owner,
        'name': 'Test',
        'description': '',
        'revision': 1,
        'public': false,
        'rules': '',
        'permissions': ['view', 'mute', 'move'],
        'members': {
          for (final id in [owner, moderator, equal, member])
            id: {
              'name': 'Member',
              'username': 'member',
              'roles': id == moderator || id == equal ? [role] : <String>[],
            },
        },
        'roles': {
          'everyone': {
            'id': 'everyone',
            'name': 'Everyone',
            'position': 0,
            'allow': ['view'],
            'deny': <String>[],
          },
          role: {
            'id': role,
            'name': 'Moderator',
            'position': 10,
            'allow': ['mute'],
            'deny': <String>[],
          },
        },
        'categories': <String, dynamic>{},
        'channels': {
          channel: {
            'id': channel,
            'name': 'Voice',
            'type': 'voice',
            'topic': '',
            'slowMode': 0,
            'category': null,
            'overrides': <String, dynamic>{},
            'permissions': ['view', 'mute'],
          },
        },
      };
      final server = CommunityServer.fromJson(data);
      expect(server.mayModerate(moderator, member, 'mute', channel), true);
      expect(server.mayModerate(moderator, member, 'move', channel), false);
      expect(server.mayModerate(moderator, equal, 'mute', channel), false);
      expect(server.mayModerate(moderator, owner, 'mute', channel), false);
      expect(server.mayModerate(member, moderator, 'mute', channel), false);
      expect(server.mayModerate(moderator, moderator, 'mute', channel), false);
      expect(server.mayModerate(owner, moderator, 'mute', channel), true);
      data['roles'][role]['allow'] = ['view'];
      data['roles'][role]['selfAssignable'] = true;
      data['onboarding'] = {'recommended': <String>[], 'roles': <String>[]};
      final optional = CommunityServer.fromJson(data);
      expect(
        optional.mayModerate(moderator, member, 'mute', channel),
        false,
        reason:
            'An optional role cannot elevate hierarchy even after disappearing from the choices',
      );
      data['roles'][role]['allow'] = ['mute'];
      expect(() => CommunityServer.fromJson(data), throwsFormatException);
      data['roles'][role]['allow'] = ['view'];
      (data['channels'][channel]['permissions'] as List).remove('mute');
      expect(server.mayModerate(moderator, member, 'mute', channel), false);
    },
  );
}
