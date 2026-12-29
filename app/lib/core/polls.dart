import 'dart:convert';
import 'models.dart';

/// Signed encrypted messages carry poll events; the transport proves the actor.
/// Older clients can still read the summary ahead of the hidden metadata.
class PollEvent {
  final String kind, poll, summary;
  final Map<String, dynamic> data;
  PollEvent._(this.kind, this.poll, this.summary, this.data);
  static final _marker = RegExp(r'\n\|\|LC25:([A-Za-z0-9_-]{1,3600})\|\|$');
  static PollEvent? parse(String text) {
    if (!text.contains('||LC25:')) return null;
    try {
      final match = _marker.firstMatch(text);
      if (match == null) return null;
      final data = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(match.group(1)!))),
      );
      if (data is! Map<String, dynamic> ||
          data['v'] != 1 ||
          data['poll'] is! String ||
          !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(data['poll'])) {
        return null;
      }
      final kind = data['kind'];
      if (kind == 'poll') {
        if (data.length != 7 ||
            data['question'] is! String ||
            data['question'].length < 1 ||
            data['question'].length > 180 ||
            data['options'] is! List ||
            data['options'].length < 2 ||
            data['options'].length > 10 ||
            data['options'].any(
              (o) => o is! String || o.trim().isEmpty || o.length > 80,
            ) ||
            data['multiple'] is! bool ||
            data['closes'] != null &&
                (data['closes'] is! int ||
                    data['closes'] < 0 ||
                    data['closes'] > 4102444800000)) {
          return null;
        }
      } else if (kind == 'vote') {
        if (data.length != 5 ||
            data['counter'] is! int ||
            data['counter'] < 1 ||
            data['counter'] > 2147483647 ||
            data['choices'] is! List ||
            data['choices'].length > 10 ||
            data['choices'].any((v) => v is! int || v < 0 || v > 9) ||
            data['choices'].toSet().length != data['choices'].length) {
          return null;
        }
      } else if (kind == 'close') {
        if (data.length != 3) return null;
      } else {
        return null;
      }
      return PollEvent._(
        kind,
        data['poll'],
        text.substring(0, match.start),
        data,
      );
    } catch (_) {
      return null;
    }
  }

  static String encode(String summary, Map<String, dynamic> data) {
    final text =
        '$summary\n||LC25:${base64UrlEncode(utf8.encode(jsonEncode(data))).replaceAll('=', '')}||';
    if (text.length > 4096 || parse(text) == null) {
      throw const FormatException('Invalid poll');
    }
    return text;
  }
}

class PollResults {
  final List<int> counts;
  final Map<String, List<int>> voters;
  final Map<String, int> counters;
  final bool closedByCreator;
  PollResults(this.counts, this.voters, this.counters, this.closedByCreator);
  static PollResults project(
    ChatMessage original,
    Iterable<ChatMessage> history,
    Set<String> members,
  ) {
    final poll = PollEvent.parse(original.originalText ?? original.text);
    if (poll?.kind != 'poll') {
      throw const FormatException('Invalid original poll');
    }
    bool sameConversation(ChatMessage message) =>
        message.communityServerId == original.communityServerId &&
        message.groupId == original.groupId &&
        (original.groupId != null || message.peerId == original.peerId);
    final voters = <String, List<int>>{}, counters = <String, int>{};
    var closed = original.deletedAt != null;
    int? closedAt;
    for (final message in history) {
      final event = PollEvent.parse(message.originalText ?? message.text);
      if (sameConversation(message) &&
          message.senderId == original.senderId &&
          message.deletedAt == null &&
          event?.kind == 'close' &&
          event?.poll == poll!.poll) {
        final time = message.serverReceivedAt ?? message.receivedAt;
        if (closedAt == null || time < closedAt) closedAt = time;
      }
    }
    final versions = <String, String>{};
    final closes = poll!.data['closes'] as int?;
    for (final message in history) {
      if (!sameConversation(message) ||
          !members.contains(message.senderId) ||
          message.deletedAt != null) {
        continue;
      }
      final event = PollEvent.parse(message.originalText ?? message.text);
      if (event?.poll != poll.poll) continue;
      if (event!.kind == 'close' && message.senderId == original.senderId) {
        closed = true;
        continue;
      }
      final accepted = message.serverReceivedAt ?? message.receivedAt;
      if (event.kind != 'vote' ||
          closes != null && accepted > closes ||
          closedAt != null && accepted > closedAt) {
        continue;
      }
      final counter = event.data['counter'] as int,
          choices = List<int>.from(event.data['choices']);
      final version = '${counter.toString().padLeft(10, '0')}:${message.id}';
      if (choices.any((v) => v >= (poll.data['options'] as List).length) ||
          poll.data['multiple'] == false && choices.length > 1 ||
          version.compareTo(versions[message.senderId] ?? '') <= 0) {
        continue;
      }
      versions[message.senderId] = version;
      counters[message.senderId] = counter;
      voters[message.senderId] = choices;
    }
    final counts = List.filled((poll.data['options'] as List).length, 0);
    for (final choices in voters.values) {
      for (final choice in choices) {
        counts[choice]++;
      }
    }
    return PollResults(counts, voters, counters, closed);
  }
}
