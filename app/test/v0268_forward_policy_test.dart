import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/communities.dart';

Map<String, dynamic> publicServer() => {
  'public': true,
  'roles': {
    'everyone': {
      'allow': ['view', 'history'],
      'deny': <String>[],
    },
  },
  'channels': {
    'parent': {
      'permissions': ['view', 'history'],
      'overrides': <String, dynamic>{},
    },
    'thread': {
      'permissions': ['view', 'history'],
      'overrides': <String, dynamic>{},
      'parent': 'parent',
      'threadPrivate': false,
    },
  },
};

void main() {
  test('Public unrestricted channels and public threads can be forwarded', () {
    expect(communityForwardAllowed(publicServer(), 'parent'), isTrue);
    expect(communityForwardAllowed(publicServer(), 'thread'), isTrue);
  });
  test(
    'Private threads and inherited private channel rules prevent resharing',
    () {
      final s = publicServer();
      s['channels']['thread']['threadPrivate'] = true;
      expect(communityForwardAllowed(s, 'thread'), isFalse);
      s['channels']['thread']['threadPrivate'] = false;
      s['channels']['parent']['overrides'] = {
        'role': {
          'allow': <String>[],
          'deny': ['view'],
        },
      };
      expect(communityForwardAllowed(s, 'thread'), isFalse);
      expect(communityForwardAllowed(s, 'parent'), isFalse);
    },
  );
  test(
    'Fresh permission revocation overrides a previously forwardable cached projection',
    () {
      final cached = publicServer(),
          fresh = Map<String, dynamic>.from(
            jsonDecode(jsonEncode(publicServer())),
          );
      fresh['channels']['thread']['permissions'] = <String>[];
      expect(communityForwardAllowed(cached, 'thread'), isTrue);
      expect(communityForwardAllowed(fresh, 'thread'), isFalse);
      fresh['public'] = false;
      expect(communityForwardAllowed(fresh, 'parent'), isFalse);
    },
  );
  test(
    'Missing ancestors, cycles and an everyone role without public history fail closed',
    () {
      final s = publicServer();
      s['channels']['thread']['parent'] = 'missing';
      expect(communityForwardAllowed(s, 'thread'), isFalse);
      s['channels']['thread']['parent'] = 'thread';
      expect(communityForwardAllowed(s, 'thread'), isFalse);
      s['roles']['everyone']['deny'] = ['history'];
      expect(communityForwardAllowed(s, 'parent'), isFalse);
    },
  );
}
