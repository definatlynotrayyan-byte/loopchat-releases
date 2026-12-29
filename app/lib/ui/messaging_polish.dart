part of 'loopchat_app.dart';

extension _MessagingPolish on _LoopHomeState {
  void _focusChanged() {
    if (mounted) _update(() {});
  }

  Future<void> _profilePopover(String id) async {
    await _memberProfile(id);
  }

  Future<void> _quickSwitcher() async {
    final search = TextEditingController();
    String? chosen;
    final ids = {...c.store.friends.keys, ...c.store.groups.keys}
        .where(
          (id) =>
              c.canDirectMessage(id) &&
              !c.store.blocked.contains(id) &&
              c.store.social.permissions[id] != DmPermission.declined,
        )
        .toList();
    await _dialog(
      'Quick Switcher',
      (dc) => StatefulBuilder(
        builder: (dc, update) {
          final query = search.text.toLowerCase().trim();
          final matches = ids
              .where(
                (id) =>
                    _name(id).toLowerCase().contains(query) ||
                    (c.store.friends[id]?.profile.handle.toLowerCase().contains(
                          query,
                        ) ??
                        false),
              )
              .take(20)
              .toList();
          void choose(String id) {
            chosen = id;
            Navigator.pop(dc);
          }

          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const Key('quickSwitcherSearch'),
                controller: search,
                autofocus: true,
                decoration: const InputDecoration(
                  hintText: 'Find a friend or group',
                  prefixIcon: Icon(Icons.search),
                ),
                onChanged: (_) => update(() {}),
                onSubmitted: (value) {
                  // Enter may arrive before the query rebuild.
                  final needle = value.trim().toLowerCase();
                  final match = ids
                      .where(
                        (id) =>
                            _name(id).toLowerCase().contains(needle) ||
                            (c.store.friends[id]?.profile.handle
                                    .toLowerCase()
                                    .contains(needle) ??
                                false),
                      )
                      .firstOrNull;
                  if (match != null) choose(match);
                },
              ),
              const SizedBox(height: 8),
              if (matches.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('No conversations found'),
                ),
              for (final id in matches)
                ListTile(
                  dense: true,
                  leading: Icon(
                    c.store.groups.containsKey(id)
                        ? Icons.group_outlined
                        : Icons.alternate_email,
                  ),
                  title: Text(_name(id)),
                  subtitle: Text(
                    c.store.groups.containsKey(id) ? 'Group' : 'Direct message',
                  ),
                  trailing: c.unreadCount(id) == 0
                      ? null
                      : Badge(label: Text('${c.unreadCount(id)}')),
                  onTap: () => choose(id),
                ),
            ],
          );
        },
      ),
    );
    search.dispose();
    if (mounted && chosen != null) {
      _openConversation(chosen!);
      _composerFocus.requestFocus();
    }
  }

  Widget _attachmentPreviews(String id) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
    child: SizedBox(
      height: 92,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          for (final asset in _attachments[id]!)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: SizedBox(
                width: 120,
                child: Stack(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: SizedBox(
                        width: 120,
                        height: 92,
                        child: InlineMedia(
                          asset: asset,
                          autoplay: false,
                          interactive: false,
                          fit: BoxFit.cover,
                        ),
                      ),
                    ),
                    Positioned(
                      left: 4,
                      bottom: 4,
                      right: 4,
                      child: ColoredBox(
                        color: const Color(0xbb15171b),
                        child: Text(
                          asset.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 10,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      right: 0,
                      top: 0,
                      child: IconButton.filledTonal(
                        tooltip: 'Remove ${asset.name}',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.close, size: 16),
                        onPressed: () =>
                            _update(() => _attachments[id]!.remove(asset)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    ),
  );

  Widget _typingIndicator(String id) {
    final group = c.store.groups[id];
    final names = c.sessions
        .where(
          (s) =>
              s.stage == FriendStage.trusted &&
              s.isTyping &&
              (group == null
                  ? s.remoteId == id && s.typingGroupId == null
                  : s.typingGroupId == id &&
                        group.members.contains(s.remoteId)),
        )
        .map((s) => s.remoteName)
        .toList();
    if (names.isEmpty) return const SizedBox.shrink();
    final label = names.length == 1
        ? '${names.first} is typing…'
        : '${names.take(2).join(' and ')}${names.length > 2 ? ' and others' : ''} are typing…';
    return Semantics(
      liveRegion: true,
      label: label,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
        child: Row(
          children: [
            TypingDots(),
            const SizedBox(width: 8),
            Text(label, style: TextStyle(fontSize: 11, color: muted)),
          ],
        ),
      ),
    );
  }

  void _incomingToast(ChatMessage message) {
    final social = c.store.social, id = message.groupId ?? message.peerId;
    final community = c.communities.serverForChannel(id);
    if (!social.notifications ||
        social.doNotDisturb ||
        community != null &&
            (!community.can('history', id) ||
                c.communities.mutedServers.contains(community.id)) ||
        social.mutedConversations.contains(id) ||
        c.communities.mutedChannels.contains(id)) {
      return;
    }
    unawaited(
      _notifications.playInAppMessageSound(message).catchError(c.report),
    );
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 4),
        width: MediaQuery.sizeOf(context).width >= 820 ? 340 : null,
        content: Text(
          social.notificationPreviews
              ? '${messageMentionsAccount(message, c.identity.id)
                    ? 'Mention · '
                    : messageRepliesToAccount(message, c.identity.id, replyOriginal(message, c.store.messages))
                    ? 'Reply · '
                    : ''}${_actorName(message.senderId)}: ${mentionPreview(message.text, user: _actorName, role: (role) => community?.roles[role]?['name'] as String? ?? 'Role')}'
              : 'New message in ${_name(id)}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        action: SnackBarAction(
          label: 'Open',
          onPressed: () => _openConversation(id),
        ),
      ),
    );
  }

  Future<void> _messageDetails(ChatMessage message) => _dialog(
    'Message details',
    (_) {
      String time(int? ms) => ms == null
          ? 'Not confirmed'
          : DateTime.fromMillisecondsSinceEpoch(ms).toLocal().toString();
      final copies = c.store.messages.where(
        (m) => m.id == message.id && m.senderId == message.senderId,
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            dense: true,
            title: const Text('Original send time'),
            subtitle: Text(time(message.timestamp)),
          ),
          for (final copy in copies) ...[
            if (message.groupId != null)
              Text(
                _name(copy.peerId),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ListTile(
              dense: true,
              title: const Text('Saved by server'),
              subtitle: Text(time(copy.serverReceivedAt)),
            ),
            ListTile(
              dense: true,
              title: const Text('Saved on recipient device'),
              subtitle: Text(
                time(
                  copy.recipientDeliveredAt ??
                      (copy.senderId != c.identity.id ? copy.receivedAt : null),
                ),
              ),
            ),
            ListTile(
              dense: true,
              title: const Text('Read'),
              subtitle: Text(time(copy.seenAt)),
            ),
          ],
        ],
      );
    },
  );
}

/// Only mounted during a genuine live typing hint; reduced motion is static.
class TypingDots extends StatefulWidget {
  const TypingDots({super.key});
  @override
  State<TypingDots> createState() => _TypingDotsState();
}

class _TypingDotsState extends State<TypingDots>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _animation.stop();
      _animation.value = 0;
    } else {
      _animation.repeat();
    }
  }

  @override
  void dispose() {
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _animation,
    builder: (_, _) => Row(
      mainAxisSize: MainAxisSize.min,
      children: List.generate(
        3,
        (index) => Padding(
          padding: const EdgeInsets.only(right: 3),
          child: Opacity(
            opacity: MediaQuery.disableAnimationsOf(context)
                ? .6
                : .35 +
                      .65 *
                          (.5 +
                              .5 *
                                  math.sin(
                                    (_animation.value - index / 5) *
                                        math.pi *
                                        2,
                                  )),
            child: Container(
              width: 4,
              height: 4,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
