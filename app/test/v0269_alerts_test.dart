import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/alert_policy.dart';
import 'package:loopchat/core/live_calls.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/outbox_lanes.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/platform/incoming_call_alerts.dart';
import 'package:loopchat/ui/message_index.dart';

final self = 'a' * 64, peer = 'b' * 64, other = 'c' * 64;
final group = 'g' * 24;
CallSnapshot invitation(int now, {String? id, bool direct = false}) =>
    CallSnapshot.fromJson({
      'id': id ?? 'q' * 24,
      'context': direct
          ? {'kind': 'direct', 'peer': self}
          : {'kind': 'group', 'group': group},
      'owner': peer,
      'createdAt': now,
      'expires': now + 60000,
      'ended': false,
      'incoming': true,
      'invited': [self, peer],
      'joined': [peer],
      'declined': <String>[],
      'speakers': <String>[],
      'raised': <String>[],
      'revision': 1,
      'moderation': <String, dynamic>{},
      'security': 'transport-encrypted',
    });

ChatMessage message(
  String text, {
  bool dm = false,
  Set<String>? mentions,
  int order = 1,
}) => ChatMessage(
  id: 'm' * 24,
  peerId: peer,
  senderId: peer,
  text: text,
  timestamp: 100,
  groupId: dm ? null : group,
  mentions: mentions,
  timelineOrder: order,
);

void main() {
  test(
    'A synchronous lane failure reports once and does not poison a later empty drain',
    () async {
      final queue = OutboxLanes<String>(
        destination: (s) => s,
        key: (s) => s,
        send: (_) => throw StateError('Synthetic failure'),
      );
      queue.add(['sample']);
      await expectLater(queue.idle, throwsStateError);
      queue.add([]);
      await queue.idle;
    },
  );
  test(
    'Voice membership uses current authorized channel snapshots, not stale duplicates or another server',
    () {
      final now = DateTime.now().millisecondsSinceEpoch,
          server = 's' * 24,
          channel = 'v' * 24;
      Map<String, dynamic> row(int revision, List<String> joined) => {
        ...invitation(now).data,
        'context': {'kind': 'channel', 'server': server, 'channel': channel},
        'revision': revision,
        'joined': joined,
      };
      final old = CallSnapshot.fromJson(row(1, [peer]));
      final current = CallSnapshot.fromJson(row(2, [self]));
      expect(voiceChannelMembers([old, current, old], server, channel, now), [
        self,
      ]);
      expect(voiceChannelMembers([old], 'x' * 24, channel, now), isEmpty);
      expect(voiceChannelMembers([old], server, channel, now + 60000), isEmpty);
      expect(
        voiceChannelMembers(
          [old, CallSnapshot.fromJson(row(3, [])..['ended'] = true)],
          server,
          channel,
          now,
        ),
        isEmpty,
      );
    },
  );
  test(
    'DND, block and per-chat mute silence calls and messages without muting other conversations',
    () {
      final store = MemoryChatStore()..social.notifications = true;
      final now = DateTime.now().millisecondsSinceEpoch;
      final call = invitation(now);
      expect(incomingCallAllowed(store, call, now), true);
      store.social.mutedConversations.add(peer);
      expect(conversationAlertsAllowed(store, peer, peer), false);
      expect(conversationAlertsAllowed(store, group, peer), true);
      expect(incomingCallAllowed(store, call, now), true);
      expect(
        incomingCallAllowed(store, invitation(now, direct: true), now),
        false,
      );
      store.social.mutedConversations.add(group);
      expect(incomingCallAllowed(store, call, now), false);
      store.social.mutedConversations.clear();
      store.social.doNotDisturb = true;
      expect(incomingCallAllowed(store, call, now), false);
      expect(conversationAlertsAllowed(store, group, other), false);
      store.social.doNotDisturb = false;
      store.blocked.add(peer);
      expect(incomingCallAllowed(store, call, now), false);
      store.blocked.clear();
      store.social.notifications = false;
      expect(incomingCallAllowed(store, call, now), false);
      expect(callInvitationAllowed(store, call, now), true);
      expect(callInvitationAllowed(store, call, now + 60000), false);
      expect(callInvitationAllowed(store, invitation(now + 10000), now), false);
    },
  );

  test(
    'Group mentions use immutable identities and server presence; quoted, forwarded and code text cannot ping',
    () {
      expect(messageMentionsAccount(message('<@$self>'), self), true);
      expect(messageMentionsAccount(message('<@$other>'), self), false);
      expect(messageMentionsAccount(message('@everyone'), self), true);
      expect(
        messageMentionsAccount(message('@everyone', dm: true), self),
        false,
      );
      expect(messageMentionsAccount(message('@here'), self), false);
      expect(
        messageMentionsAccount(message('@here', mentions: {self}), self),
        true,
      );
      for (final text in [
        '`<@$self>`',
        '> <@$self>',
        '↪ Forwarded\n<@$self>',
      ]) {
        expect(
          messageMentionsAccount(message(text), self),
          false,
          reason: text,
        );
      }
      expect(
        mentionPreview(
          '<@$self> <@&${'r' * 24}>',
          user: (_) => 'Sample user',
          role: (_) => 'Helpers',
        ),
        '@Sample user @Helpers',
      );
    },
  );

  test(
    'Unread and mention badges deduplicate copies, update @here routing and clear on read or deletion',
    () {
      final store = MemoryChatStore();
      final m = message('@here');
      store.messages.addAll([m, message('@here')]);
      final index = MessageIndex(store, self);
      expect(index.unread[group], hasLength(1));
      expect(index.mentions[group], isNull);
      m.mentions.add(self);
      index.refresh(store, self);
      expect(index.mentions[group], hasLength(1));
      store.messages.last.deletedAt = 101;
      m.deletedAt = 101;
      index.refresh(store, self);
      expect(index.unread[group], isNull);
      m.deletedAt = null;
      store.social.readOrder[group] = 1;
      index.refresh(store, self);
      expect(index.mentions[group], isNull);
      expect(index.unread[group], isNull);
    },
  );

  test(
    'A blocked destination does not hold other peers; per-peer order and concurrency remain bounded',
    () async {
      final hold = Completer<void>(), started = Completer<void>();
      final sent = <String>[];
      var active = 0, peak = 0;
      final sending = runOutboxLanes(
        ['a1', 'a2', 'b1', 'b2', 'c1', 'd1', 'e1'],
        destination: (m) => m[0],
        send: (m) async {
          active++;
          if (active > peak) peak = active;
          try {
            if (m == 'a1') {
              started.complete();
              await hold.future;
            }
            sent.add(m);
          } finally {
            active--;
          }
        },
      );
      await started.future;
      await Future<void>.delayed(Duration.zero);
      expect(sent, containsAllInOrder(['b1', 'b2']));
      expect(sent, contains('e1'));
      expect(sent, isNot(contains('a2')));
      expect(peak, lessThanOrEqualTo(4));
      hold.complete();
      await sending;
      expect(sent.indexOf('a1'), lessThan(sent.indexOf('a2')));
    },
  );

  test(
    'A failed lane leaves newer messages queued while other peers progress',
    () async {
      final sent = <String>[];
      await expectLater(
        runOutboxLanes(
          ['a1', 'a2', 'b1'],
          destination: (m) => m[0],
          send: (m) async {
            if (m == 'a1') throw StateError('Synthetic offline peer');
            sent.add(m);
          },
        ),
        throwsStateError,
      );
      expect(sent, ['b1']);
    },
  );

  test(
    'Ringing is deduplicated and a DND/answer racing an OS request cancels its late completion',
    () async {
      final showing = Completer<void>(), hold = Completer<void>();
      final events = <String>[];
      final alerts = IncomingCallAlerts(
        ring: (c, sound) async {
          events.add('ring:${c.id}');
          showing.complete();
          await hold.future;
        },
        cancel: (c) async {
          events.add('cancel:${c.id}');
        },
        report: (e) => fail('$e'),
      );
      final c = invitation(DateTime.now().millisecondsSinceEpoch);
      final first = alerts.update(c, sound: true);
      await showing.future;
      final duplicate = alerts.update(c, sound: true);
      final stopping = alerts.update(null, sound: true);
      hold.complete();
      await Future.wait([first, duplicate, stopping]);
      expect(events, ['ring:${c.id}', 'cancel:${c.id}']);
      await alerts.close();
    },
  );

  test(
    'A ringing call re-presents in the background even when old toast cancellation fails',
    () async {
      final events = <String>[], errors = <Object>[];
      final alerts = IncomingCallAlerts(
        ring: (call, sound) async => events.add('ring:${call.id}'),
        cancel: (call) async {
          events.add('cancel:${call.id}');
          throw StateError('Toast service unavailable');
        },
        report: errors.add,
      );
      final call = invitation(DateTime.now().millisecondsSinceEpoch);
      await alerts.update(call, sound: true);
      await alerts.update(call, sound: true);
      expect(events, ['ring:${call.id}']);
      await alerts.update(call, sound: true, background: true);
      expect(events, [
        'ring:${call.id}',
        'cancel:${call.id}',
        'ring:${call.id}',
      ]);
      expect(errors, hasLength(1));
      await alerts.update(call, sound: true, background: true);
      expect(events, hasLength(3));
      await alerts.close();
    },
  );

  testWidgets(
    'Ringing expires after 60 seconds and never replays an expired invitation',
    (tester) async {
      var now = DateTime.utc(2026, 10, 27);
      final events = <String>[];
      final alerts = IncomingCallAlerts(
        clock: () => now,
        ring: (_, sound) async {
          events.add('ring:$sound');
        },
        cancel: (_) async {
          events.add('cancel');
        },
        report: (e) => fail('$e'),
      );
      final c = invitation(now.millisecondsSinceEpoch);
      unawaited(alerts.update(c, sound: false));
      await tester.pump();
      expect(events, ['ring:false']);
      now = now.add(const Duration(seconds: 60));
      await tester.pump(const Duration(seconds: 60));
      expect(events, ['ring:false', 'cancel']);
      unawaited(alerts.update(c, sound: true));
      await tester.pump();
      expect(events.length, 2);
      unawaited(alerts.close());
      await tester.pump();
    },
  );
}
