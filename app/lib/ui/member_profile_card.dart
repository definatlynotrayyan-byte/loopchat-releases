import 'package:flutter/material.dart';
import '../core/profile.dart';
import 'profile_widgets.dart';

/// Public profile only: private account notes are deliberately not an input.
class MemberProfileCard extends StatelessWidget {
  final UserProfile profile;
  final String name, username, contextName;
  final List<({String name, int color})> roles;
  final bool owner;
  final Widget? actions, moderation;
  final Widget? banner;
  const MemberProfileCard({
    super.key,
    required this.profile,
    required this.name,
    required this.username,
    this.contextName = '',
    this.roles = const [],
    this.owner = false,
    this.actions,
    this.moderation,
    this.banner,
  });

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SizedBox(
        height: 166,
        child: Stack(
          children: [
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              height: 120,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: banner ?? ProfileBanner(profile: profile),
              ),
            ),
            Positioned(
              left: 16,
              bottom: 0,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surface,
                  shape: BoxShape.circle,
                ),
                child: Padding(
                  padding: const EdgeInsets.all(5),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(48),
                    onTap: profile.avatar == null
                        ? null
                        : () => showDialog<void>(
                            context: context,
                            builder: (ctx) => Dialog(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 560,
                                  maxHeight: 560,
                                ),
                                child: Stack(
                                  children: [
                                    AspectRatio(
                                      aspectRatio: 1,
                                      child: InlineMedia(
                                        asset: profile.avatar!,
                                        fit: BoxFit.contain,
                                      ),
                                    ),
                                    Positioned(
                                      top: 4,
                                      right: 4,
                                      child: IconButton(
                                        tooltip: 'Close photo',
                                        onPressed: () => Navigator.pop(ctx),
                                        icon: const Icon(Icons.close),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                    child: Semantics(
                      label: 'View $name profile photo',
                      button: profile.avatar != null,
                      child: ProfileAvatar(
                        profile: profile,
                        name: name,
                        size: 80,
                        animateVideo: !MediaQuery.disableAnimationsOf(context),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              top: 0,
              right: 0,
              child: IconButton(
                tooltip: 'Close profile',
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close),
              ),
            ),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              name,
              style: Theme.of(
                context,
              ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
            ),
            if (username.isNotEmpty)
              Text('@$username', style: Theme.of(context).textTheme.bodySmall),
            if (profile.pronouns.isNotEmpty)
              Text(
                profile.pronouns,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            if (contextName.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  contextName,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            const SizedBox(height: 12),
            Text(
              '${profile.status == ProfileStatus.invisible ? 'Offline' : switch (profile.status) {
                      ProfileStatus.available => 'Available',
                      ProfileStatus.away => 'Away',
                      ProfileStatus.doNotDisturb => 'Do not disturb',
                      ProfileStatus.gaming => 'Gaming',
                      ProfileStatus.sleeping => 'Sleeping',
                      _ => 'Offline',
                    }}${profile.statusMessage.isEmpty ? '' : ' · ${profile.statusMessage}'}',
            ),
            const SizedBox(height: 16),
            const Text(
              'About me',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            SelectableText(
              profile.about.isEmpty ? 'Nothing here yet.' : profile.about,
            ),
            if (owner || roles.isNotEmpty) ...[
              const SizedBox(height: 16),
              const Text(
                'Roles',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  if (owner)
                    const Chip(
                      avatar: Icon(Icons.workspace_premium, size: 16),
                      label: Text('Server owner'),
                    ),
                  for (final role in roles)
                    Chip(
                      avatar: Icon(
                        Icons.circle,
                        size: 10,
                        color: Color(role.color),
                      ),
                      label: Text(role.name),
                    ),
                ],
              ),
            ],
            if (actions != null)
              Padding(padding: const EdgeInsets.only(top: 16), child: actions),
            if (moderation != null) ...[
              const Divider(height: 28),
              const Text(
                'Moderation',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              moderation!,
            ],
          ],
        ),
      ),
    ],
  );
}
