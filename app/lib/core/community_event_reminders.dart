import 'communities.dart';

typedef CommunityReminder = ({String key, String channel, int startsAt});

/// Plan from the authorized metadata snapshot, never from untrusted push data.
/// The original start time is part of the key so a reschedule can remind again.
({List<CommunityReminder> due, int? nextAt}) communityReminderPlan({
  required Iterable<CommunityServer> servers,
  required String account,
  required int now,
  required Map<String, dynamic> seen,
  required Set<String> muted,
}) {
  final due = <CommunityReminder>[];
  int? next;
  for (final s in servers) {
    if (muted.contains(s.id)) continue;
    for (final e in s.events.values) {
      if (e['cancelled'] == true ||
          !(e['interested'] as List).contains(account) ||
          !s.can('view', e['channel']) ||
          muted.contains(e['channel']) ||
          e['startsAt'] <= now) {
        continue;
      }
      final key = '${s.id}:${e['id']}:${e['startsAt']}';
      if (seen.containsKey(key)) continue;
      final at = (e['startsAt'] as int) - 600000;
      if (at <= now) {
        due.add((key: key, channel: e['channel'], startsAt: e['startsAt']));
      } else if (next == null || at < next) {
        next = at;
      }
    }
  }
  due.sort((a, b) => a.startsAt.compareTo(b.startsAt));
  return (due: due, nextAt: next);
}
