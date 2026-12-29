import 'package:flutter/material.dart';
import '../controller.dart';
import '../core/communities.dart';
import '../core/profile.dart';
import 'member_profile_card.dart';
import 'profile_widgets.dart';
import 'problem_feedback.dart';

class MemberProfileDialog extends StatefulWidget {
  final LoopController controller;
  final String member;
  final String? server, group;
  const MemberProfileDialog({
    super.key,
    required this.controller,
    required this.member,
    this.server,
    this.group,
  });
  @override
  State<MemberProfileDialog> createState() => _MemberProfileDialogState();
}

class _MemberProfileDialogState extends State<MemberProfileDialog> {
  LoopController get c => widget.controller;
  bool busy = false;
  String? problem;
  @override
  void initState() {
    super.initState();
    if (widget.member != c.identity.id) {
      _run(() async {
        await c.openMemberContact(
          widget.member,
          server: widget.server,
          group: widget.group,
        );
        // Opening the card must not lock Message/Add Friend behind a large avatar download.
        c.refreshProfiles(peer: widget.member).catchError((Object _) {});
      });
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      problem = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) setState(() => problem = friendlyProblem(error.toString()));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _contactAction(String id, bool block) => _run(() async {
    final approved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(block ? 'Block this user?' : 'Remove this friendship?'),
        content: Text(
          block
              ? 'Messages and friend requests from this account will be blocked. You can unblock them in Settings.'
              : 'Your saved messages stay on this device. You can send a friend request again later.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(block ? 'Block' : 'Unfriend'),
          ),
        ],
      ),
    );
    if (approved != true || !mounted) return;
    if (block) {
      await c.blockFriend(id);
    } else {
      await c.removeFriend(id);
    }
  });

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: c,
    builder: (context, _) {
      final id = widget.member, self = id == c.identity.id;
      CommunityServer? server = c.communities.servers
          .where((s) => s.id == widget.server)
          .firstOrNull;
      final member = server?.members[id], friend = c.store.friends[id];
      final profile = self ? c.store.profile : friend?.profile ?? UserProfile();
      final name = self
          ? c.store.profileName
          : friend?.name ?? member?['name'] as String? ?? 'Member';
      final username = self
          ? (c.onlineUsername.isEmpty ? profile.handle : c.onlineUsername)
          : member?['username'] as String? ?? profile.handle;
      final isFriend = friend != null && !friend.groupContact;
      final request = c.onlineRequests
          .where((r) => r.identity == id && r.status == 'pending')
          .firstOrNull;
      final blocked = c.store.blocked.contains(id);
      Widget action(String title, String value, IconData icon) =>
          TextButton.icon(
            onPressed: busy ? null : () => Navigator.pop(context, value),
            icon: Icon(icon, size: 18),
            label: Text(title),
          );
      final moderations = <Widget>[
        if (server?.mayModerate(c.identity.id, id, 'manageRole') == true)
          action('Manage roles', 'roles', Icons.manage_accounts_outlined),
        if (server?.mayModerate(c.identity.id, id, 'timeout') == true)
          action('Timeout / remove timeout', 'timeout', Icons.timer_outlined),
        if (server?.mayModerate(c.identity.id, id, 'kick') == true)
          action('Kick member', 'kick', Icons.person_remove_outlined),
        if (server != null &&
            (self && server.can('manageNickname') ||
                server.mayModerate(c.identity.id, id, 'manageNickname')))
          action('Change server nickname', 'nickname', Icons.badge_outlined),
        if (server?.mayModerate(c.identity.id, id, 'ban') == true)
          action('Ban member', 'ban', Icons.block),
        if (server?.owner == c.identity.id &&
            !self &&
            member != null &&
            member['bot'] != true)
          action(
            'Transfer ownership',
            'transfer',
            Icons.workspace_premium_outlined,
          ),
      ];
      return Dialog(
        insetPadding: const EdgeInsets.all(16),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 440,
            maxHeight: MediaQuery.sizeOf(context).height - 32,
          ),
          child: SingleChildScrollView(
            child: MemberProfileCard(
              profile: profile,
              name: name,
              username: username,
              contextName: server == null
                  ? ''
                  : '${member?['nickname'] == null || member!['nickname'].isEmpty ? '' : '${member['nickname']} · '}${server.name}',
              owner: server?.owner == id,
              roles: [
                for (final role in member?['roles'] ?? const [])
                  if (server?.roles[role] != null)
                    (
                      name:
                          '${server!.roles[role]['icon'] ?? ''} ${server.roles[role]['name']}'
                              .trim(),
                      color: server.roles[role]['color'] as int? ?? 0xff84c9b6,
                    ),
              ],
              banner: ProfileBanner(profile: profile, load: c.loadBanner),
              actions: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (self)
                    action('Edit profile', 'edit-profile', Icons.edit_outlined)
                  else if (!blocked)
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          onPressed: busy
                              ? null
                              : () => _run(() async {
                                  await c.openMemberContact(
                                    id,
                                    server: widget.server,
                                    group: widget.group,
                                    message: true,
                                  );
                                  if (context.mounted) {
                                    Navigator.pop(context, 'message');
                                  }
                                }),
                          icon: const Icon(Icons.chat_bubble_outline, size: 18),
                          label: const Text('Message'),
                        ),
                        OutlinedButton.icon(
                          onPressed:
                              busy ||
                                  isFriend ||
                                  request != null && !request.incoming ||
                                  username.isEmpty
                              ? null
                              : () => _run(() async {
                                  if (request?.incoming == true) {
                                    await c.decideOnlineFriend(
                                      request!,
                                      'accept',
                                    );
                                  } else {
                                    await c.addFriendByUsername(
                                      username,
                                      expectedIdentity: id,
                                    );
                                  }
                                }),
                          icon: Icon(
                            isFriend ? Icons.check : Icons.person_add_alt_1,
                            size: 18,
                          ),
                          label: Text(
                            isFriend
                                ? 'Friends'
                                : request?.incoming == true
                                ? 'Accept friend request'
                                : request != null
                                ? 'Request sent'
                                : 'Add Friend',
                          ),
                        ),
                      ],
                    ),
                  if (!self && !blocked && friend != null)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Mute this DM'),
                      subtitle: const Text(
                        'Silence messages, mentions and call ringing.',
                      ),
                      value: c.store.social.mutedConversations.contains(id),
                      onChanged: busy
                          ? null
                          : (value) =>
                                _run(() => c.setConversationMuted(id, value)),
                    ),
                  if (!self && !blocked && friend != null)
                    Wrap(
                      spacing: 8,
                      children: [
                        if (isFriend)
                          TextButton(
                            onPressed: busy
                                ? null
                                : () => _contactAction(id, false),
                            child: const Text('Unfriend'),
                          ),
                        TextButton(
                          onPressed: busy
                              ? null
                              : () => _contactAction(id, true),
                          child: const Text('Block user'),
                        ),
                      ],
                    ),
                  if (blocked) const Text('You blocked this user.'),
                  if (busy)
                    const Padding(
                      padding: EdgeInsets.only(top: 10),
                      child: LinearProgressIndicator(minHeight: 2),
                    ),
                  if (problem != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        problem!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                ],
              ),
              moderation: moderations.isEmpty
                  ? null
                  : Wrap(spacing: 4, children: moderations),
            ),
          ),
        ),
      );
    },
  );
}
