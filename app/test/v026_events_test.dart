import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/communities.dart';
import 'package:loopchat/core/community_event_reminders.dart';
import 'package:loopchat/core/social.dart';

const account =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const serverId = 'ssssssssssssssssssssssss',
    channelId = 'cccccccccccccccccccccccc';
const eventId = 'eeeeeeeeeeeeeeeeeeeeeeee';
Map<String, dynamic> metadata() => {
  'id': serverId,
  'owner': account,
  'name': 'Friends',
  'description': '',
  'revision': 1,
  'public': false,
  'rules': '',
  'permissions': ['view', 'history'],
  'members': {
    account: {'roles': <String>[], 'name': 'Alex', 'username': 'alex'},
  },
  'roles': {
    'everyone': {
      'id': 'everyone',
      'name': 'Everyone',
      'position': 0,
      'allow': ['view', 'history'],
      'deny': <String>[],
    },
  },
  'categories': <String, dynamic>{},
  'channels': {
    channelId: {
      'id': channelId,
      'name': 'Plans',
      'topic': '',
      'type': 'text',
      'slowMode': 0,
      'category': null,
      'overrides': <String, dynamic>{},
      'permissions': ['view', 'history'],
    },
  },
  'events': {
    eventId: {
      'id': eventId,
      'name': 'Game night',
      'description': 'Bring snacks',
      'creator': account,
      'host': account,
      'channel': channelId,
      'startsAt': 2000000,
      'cancelled': false,
      'interested': [account],
    },
  },
};

void main() {
  test(
    'Reminder plan honors explicit interest, access, time, mute and persisted deduplication; rescheduling creates a new reminder',
    () {
      final data = metadata();
      ({List<CommunityReminder> due, int? nextAt}) plan(
        int now, {
        Set<String> muted = const {},
        Map<String, dynamic> seen = const {},
      }) => communityReminderPlan(
        servers: [CommunityServer.fromJson(data)],
        account: account,
        now: now,
        seen: seen,
        muted: muted,
      );
      expect(plan(1000000).nextAt, 1400000);
      final first = plan(1500000).due.single;
      expect(first.channel, channelId);
      expect(plan(1500000, seen: {first.key: first.startsAt}).due, isEmpty);
      expect(
        plan(2000000).due,
        isEmpty,
        reason: 'A late wake must not announce an expired event',
      );
      expect(plan(1500000, muted: {serverId}).due, isEmpty);
      expect(plan(1500000, muted: {channelId}).due, isEmpty);
      data['events'][eventId]['startsAt'] = 2100000;
      expect(
        plan(1500000, seen: {first.key: first.startsAt}).due.single.key,
        isNot(first.key),
      );
      data['events'][eventId]['interested'] = <String>[];
      expect(plan(1600000).due, isEmpty);
      data['events'][eventId]['interested'] = [account];
      data['events'][eventId]['cancelled'] = true;
      expect(plan(1600000).due, isEmpty);
      data['events'][eventId]['cancelled'] = false;
      data['channels'][channelId]['permissions'] = <String>[];
      expect(
        plan(1600000).due,
        isEmpty,
        reason: 'Revoked channel access suppresses cached reminders',
      );
    },
  );

  test(
    'Event cache validates identities, channel bindings, duplicate interest and timestamps without resetting valid saved data',
    () {
      final good = metadata();
      final state = SocialState();
      state.communities['servers'] = {serverId: good};
      state.communities['eventReminders'] = {
        '$serverId:$eventId:2000000': 2000000,
      };
      final restored = SocialState.fromJson(
        jsonDecode(jsonEncode(state.toJson())),
      );
      expect(
        restored.communities['servers'][serverId]['events'][eventId]['name'],
        'Game night',
      );
      for (final field in ['host', 'channel', 'startsAt', 'interested']) {
        final bad = jsonDecode(jsonEncode(good)) as Map<String, dynamic>;
        bad['events'][eventId][field] = switch (field) {
          'host' => 'not-an-identity',
          'channel' => 'missing-channel',
          'startsAt' => 'tomorrow',
          _ => [account, account],
        };
        expect(
          () => CommunityServer.fromJson(bad),
          throwsFormatException,
          reason: field,
        );
      }
      expect(
        () => validateCommunityCache({
          'eventReminders': {'event': 'bad'},
        }),
        throwsFormatException,
      );
    },
  );
}
