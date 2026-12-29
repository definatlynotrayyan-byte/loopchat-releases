import 'models.dart';
import 'polls.dart';
import 'social.dart';
import 'store.dart';

/// The caller must obtain actor from a pinned TLS session or verified JWS.
/// Wire fields never choose the authenticated author.
class ChatControls {
  final ChatStore store;
  final String localId;
  ChatControls(this.store, this.localId);

  void validate(ChatMutation event, String actor) {
    for (final message in targets(event, actor)) {
      final poll = PollEvent.parse(message.originalText ?? message.text);
      if (poll != null &&
          (event.kind == MutationKind.edit ||
              event.kind == MutationKind.delete && poll.kind != 'poll')) {
        throw const FormatException('Poll event history is immutable');
      }
    }
    if (event.peerId != localId ||
        !store.friends.containsKey(actor) ||
        store.blocked.contains(actor)) {
      throw const FormatException('Untrusted chat control');
    }
    final group = store.groups[event.groupId];
    if (event.groupId != null &&
        (group == null ||
            !group.members.contains(actor) ||
            !group.members.contains(localId) ||
            !group.members.contains(event.messageSenderId))) {
      throw const FormatException('Unauthorized group chat control');
    }
    if (event.groupId == null &&
        store.friends[actor]?.groupContact == true &&
        store.social.memberContacts[actor] != true) {
      throw const FormatException(
        'Group members need private-message approval',
      );
    }
    if (event.groupId == null &&
        actor != event.messageSenderId &&
        localId != event.messageSenderId) {
      throw const FormatException('Chat control targets another conversation');
    }
    if ((event.kind == MutationKind.edit ||
            event.kind == MutationKind.delete) &&
        actor != event.messageSenderId) {
      throw const FormatException('Only the sender can change this message');
    }
    if (event.kind == MutationKind.pin &&
        group != null &&
        group.ownerId != actor &&
        !group.admins.contains(actor)) {
      throw const FormatException('Only the group owner can pin messages');
    }
  }

  List<ChatMessage> targets(ChatMutation event, String actor) => store.messages
      .where(
        (message) =>
            message.id == event.messageId &&
            message.senderId == event.messageSenderId &&
            message.groupId == event.groupId &&
            message.communityServerId == null &&
            (event.groupId != null || message.peerId == actor),
      )
      .toList();

  void remember(String id, {String? actor}) {
    store.social.appliedMutationIds.add('${actor ?? localId}:$id');
    while (store.social.appliedMutationIds.length > 4096) {
      store.social.appliedMutationIds.remove(
        store.social.appliedMutationIds.first,
      );
    }
  }

  String versionOf(ChatMutation event) =>
      '${event.timestamp.toString().padLeft(13, '0')}:${event.id}';

  void apply(ChatMutation event, String actor) {
    validate(event, actor);
    for (final message in targets(event, actor)) {
      final key = event.kind == MutationKind.reaction
          ? 'reaction:$actor:${event.emoji}'
          : event.kind.name;
      final version = versionOf(event);
      if ((message.mutationVersions[key] ?? '').compareTo(version) >= 0) {
        continue;
      }
      if (message.mutationVersions.length >= 300 &&
          !message.mutationVersions.containsKey(key)) {
        throw const FormatException('Chat control version limit reached');
      }
      switch (event.kind) {
        case MutationKind.edit:
          if (message.deletedAt == null) {
            message.originalText ??= message.text;
            message.text = event.text!;
            message.editedAt = event.timestamp;
          }
        case MutationKind.delete:
          message
            ..text = ''
            ..originalText = null
            ..media = null
            ..gif = null
            ..file = null
            ..fileUploaded = false
            ..filePaused = false
            ..deletedAt = event.timestamp
            ..pinnedAt = null
            ..pinnedBy = null
            ..mailboxEnvelope = null;
          message.reactions.clear();
          message.reactionVisuals.clear();
        case MutationKind.reaction:
          if (message.deletedAt == null) {
            if (!message.reactions.containsKey(event.emoji) &&
                message.reactions.length >= 16 &&
                event.active!) {
              throw const FormatException('Reaction limit reached');
            }
            final actors = message.reactions.putIfAbsent(
              event.emoji!,
              () => {},
            );
            if (event.active!) {
              if (actors.length >= 100 && !actors.contains(actor)) {
                throw const FormatException('Reaction limit reached');
              }
              actors.add(actor);
              if (event.visual != null) {
                message.reactionVisuals[event.emoji!] = event.visual!;
              }
            } else {
              actors.remove(actor);
            }
            if (actors.isEmpty) {
              message.reactions.remove(event.emoji);
              message.reactionVisuals.remove(event.emoji);
            }
          }
        case MutationKind.pin:
          if (message.deletedAt == null) {
            message
              ..pinnedAt = event.active! ? event.timestamp : null
              ..pinnedBy = event.active! ? actor : null;
          }
      }
      message.mutationVersions[key] = version;
    }
  }

  void applyDeferred(ChatMessage message) {
    final events =
        store.social.deferredMutations
            .where(
              (event) =>
                  event.messageId == message.id &&
                  event.messageSenderId == message.senderId &&
                  event.groupId == message.groupId,
            )
            .toList()
          ..sort((a, b) => a.timestamp.compareTo(b.timestamp));
    for (final event in events) {
      final actor = event.authorId;
      if (actor == null) {
        throw const FormatException('Missing authenticated author');
      }
      // A later block or removal revokes previously deferred controls too.
      try {
        validate(event, actor);
      } on FormatException {
        store.social.deferredMutations.remove(event);
        continue;
      }
      apply(event, actor);
      store.social.deferredMutations.remove(event);
      remember(event.id, actor: actor);
    }
  }

  Future<void> receive(ChatMutation input, String actor) async {
    validate(input, actor);
    final event = input.withAuthor(actor);
    if (store.social.appliedMutationIds.contains('$actor:${event.id}') ||
        store.social.deferredMutations.any(
          (saved) => saved.id == event.id && saved.authorId == actor,
        )) {
      return;
    }
    final messages = targets(event, actor);
    final snapshots = <int, ChatMessage>{
      for (final message in messages)
        store.messages.indexOf(message): ChatMessage.fromJson(message.toJson()),
    };
    final priorApplied = Set<String>.of(store.social.appliedMutationIds);
    try {
      if (messages.isEmpty) {
        if (store.social.deferredMutations.length >= 200) {
          throw const FormatException('Deferred chat control limit reached');
        }
        store.social.deferredMutations.add(event);
      } else {
        apply(event, actor);
        remember(event.id, actor: actor);
      }
      await store.save();
    } catch (_) {
      for (final entry in snapshots.entries) {
        store.messages[entry.key] = entry.value;
      }
      store.social.deferredMutations.removeWhere(
        (saved) => saved.id == event.id && saved.authorId == actor,
      );
      store.social.appliedMutationIds
        ..clear()
        ..addAll(priorApplied);
      rethrow;
    }
  }
}
