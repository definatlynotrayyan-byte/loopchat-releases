part of 'community_screen.dart';

extension _CommunityOnboarding on _CommunityScreenState {
  bool get _supportsOnboarding =>
      (c.communities.state['features'] as List? ?? const []).contains(
        'onboarding-v1',
      );

  Widget _voiceLobby(CommunityServer s, Map<String, dynamic> channel) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.all(12),
        child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (MediaQuery.sizeOf(context).width < 900)
              IconButton(
                tooltip: 'Channels',
                onPressed: () => _scaffold.currentState?.openDrawer(),
                icon: const Icon(Icons.menu),
              ),
            Text(
              channel['name'],
              style: Theme.of(context).textTheme.titleLarge,
            ),
          ],
        ),
      ),
      Expanded(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  channel['type'] == 'stage'
                      ? Icons.mic_none
                      : Icons.headphones_outlined,
                  size: 48,
                ),
                const SizedBox(height: 16),
                Text(
                  channel['type'] == 'stage'
                      ? 'A stage for your server'
                      : 'Hang out in voice',
                  style: Theme.of(context).textTheme.titleLarge,
                  textAlign: TextAlign.center,
                ),
                if (channel['topic'] != '')
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(channel['topic'], textAlign: TextAlign.center),
                  ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: s.can('connect', channel['id'])
                      ? () => _joinVoiceChannel(s, channel)
                      : null,
                  icon: const Icon(Icons.headphones_outlined),
                  label: const Text('Open voice channel'),
                ),
                TextButton(
                  onPressed: () => _showVoiceMembers(s, channel),
                  child: const Text("See who's here"),
                ),
                if (_voiceErrors[channel['id']] != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(
                      _voiceErrors[channel['id']]!,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    ],
  );

  Future<void> _onboardingEditor() async {
    final s = selected;
    if (s == null || !s.can('manageServer')) return;
    final channels = Set<String>.from(s.onboarding['recommended']),
        roles = Set<String>.from(s.onboarding['roles']);
    var saving = false;
    String? error;
    await _showCommunityDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => PopScope(
          canPop: !saving,
          child: AlertDialog(
            title: const Text('Set up welcome'),
            content: SizedBox(
              width: 460,
              height: 400,
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (error != null)
                      Text(
                        error!,
                        style: TextStyle(
                          color: Theme.of(ctx).colorScheme.error,
                        ),
                      ),
                    const Text(
                      'Recommended channels',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const Text(
                      'Members only see recommendations they can access.',
                    ),
                    for (final ch in s.channels.values.where(
                      (ch) => ch['parent'] == null,
                    ))
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(ch['name']),
                        value: channels.contains(ch['id']),
                        onChanged: saving
                            ? null
                            : (v) => update(
                                () => v == true
                                    ? channels.add(ch['id'])
                                    : channels.remove(ch['id']),
                              ),
                      ),
                    const Divider(),
                    const Text(
                      'Optional roles',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const Text(
                      'Members can choose these roles. They never grant moderation authority, even after being removed from the choices.',
                    ),
                    for (final role in s.roles.values.where(
                      (r) => r['id'] != 'everyone',
                    ))
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(role['name']),
                        value: roles.contains(role['id']),
                        subtitle: s.optionalRoleSafe(role['id'])
                            ? null
                            : const Text('Contains administrative permissions'),
                        onChanged: saving || !s.optionalRoleSafe(role['id'])
                            ? null
                            : (v) => update(
                                () => v == true
                                    ? roles.add(role['id'])
                                    : roles.remove(role['id']),
                              ),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: saving
                    ? null
                    : () async {
                        update(() {
                          saving = true;
                          error = null;
                        });
                        try {
                          await c.communities.command(s.id, 'onboarding-set', {
                            'recommended': channels.toList(),
                            'roles': roles.toList(),
                          });
                          if (ctx.mounted) Navigator.pop(ctx);
                        } catch (e) {
                          if (ctx.mounted) {
                            update(() {
                              saving = false;
                              error = e.toString().replaceFirst(
                                'Bad state: ',
                                '',
                              );
                            });
                          }
                        }
                      },
                child: Text(saving ? 'Saving…' : 'Save'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _welcomeCommunity() async {
    final initial = selected;
    if (initial == null) return;
    final picked = Set<String>.from(
      (initial.members[c.identity.id]?['roles'] as List? ?? const []).where(
        (id) => (initial.onboarding['roles'] as List).contains(id),
      ),
    );
    var saving = false;
    var accepted =
        initial.data['rules'] == '' ||
        initial.members[c.identity.id]?['rulesVersion'] ==
            initial.data['rulesVersion'];
    var displayedRulesVersion = initial.data['rulesVersion'];
    String? error;
    final channel = await _showCommunityDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AnimatedBuilder(
          animation: c,
          builder: (ctx, _) {
            final s = c.communities.servers
                .where((s) => s.id == initial.id)
                .firstOrNull;
            if (s == null) {
              return AlertDialog(
                title: const Text('Server unavailable'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Close'),
                  ),
                ],
              );
            }
            if (displayedRulesVersion != s.data['rulesVersion']) {
              displayedRulesVersion = s.data['rulesVersion'];
              accepted = s.data['rules'] == '';
            }
            Future<void> finish([String? channel]) async {
              update(() {
                saving = true;
                error = null;
              });
              try {
                final available = Set<String>.from(s.onboarding['roles']);
                final current = Set<String>.from(
                  (s.members[c.identity.id]?['roles'] as List? ?? const [])
                      .where((id) => available.contains(id)),
                );
                final chosen = picked.intersection(available);
                final needsRules =
                    s.data['rules'] != '' &&
                    s.members[c.identity.id]?['rulesVersion'] !=
                        s.data['rulesVersion'];
                if (!current.containsAll(chosen) ||
                    !chosen.containsAll(current) ||
                    needsRules) {
                  await c.communities.command(s.id, 'onboarding-choose', {
                    'roles': chosen.toList(),
                    if (needsRules && accepted)
                      'rulesVersion': s.data['rulesVersion'],
                  });
                }
                if (ctx.mounted) Navigator.pop(ctx, channel);
              } catch (e) {
                if (ctx.mounted) {
                  update(() {
                    saving = false;
                    error = e.toString().replaceFirst('Bad state: ', '');
                  });
                }
              }
            }

            return PopScope(
              canPop: !saving,
              child: AlertDialog(
                title: Text('Welcome to ${s.name}'),
                content: SizedBox(
                  width: 470,
                  height: 420,
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (error != null)
                          Text(
                            error!,
                            style: TextStyle(
                              color: Theme.of(ctx).colorScheme.error,
                            ),
                          ),
                        if (s.description.isNotEmpty) Text(s.description),
                        const SizedBox(height: 12),
                        const Text(
                          'Choose a channel to start talking. Use the microphone button in a voice or stage channel when you’re ready to join.',
                        ),
                        if (s.data['rules'] != '') ...[
                          const SizedBox(height: 16),
                          const Text(
                            'Server rules',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                          Text(s.data['rules']),
                          CheckboxListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('I agree to these rules'),
                            value: accepted,
                            onChanged: saving
                                ? null
                                : (v) => update(() => accepted = v == true),
                          ),
                        ],
                        if ((s.onboarding['roles'] as List).isNotEmpty) ...[
                          const SizedBox(height: 16),
                          const Text(
                            'Choose your roles (optional)',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                          for (final id in s.onboarding['roles'])
                            CheckboxListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(s.roles[id]['name']),
                              value: picked.contains(id),
                              onChanged: saving
                                  ? null
                                  : (v) => update(
                                      () => v == true
                                          ? picked.add(id)
                                          : picked.remove(id),
                                    ),
                            ),
                        ],
                        if ((s.onboarding['recommended'] as List)
                            .isNotEmpty) ...[
                          const SizedBox(height: 16),
                          const Text(
                            'Start here',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                          for (final id in s.onboarding['recommended'])
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: Icon(
                                [
                                      'voice',
                                      'stage',
                                    ].contains(s.channels[id]['type'])
                                    ? Icons.headphones_outlined
                                    : Icons.tag,
                              ),
                              key: ValueKey('welcomeChannel:$id'),
                              title: Text(s.channels[id]['name']),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: saving || !accepted
                                  ? null
                                  : () => finish(id),
                            ),
                        ],
                      ],
                    ),
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: saving ? null : () => Navigator.pop(ctx),
                    child: const Text('Close'),
                  ),
                  FilledButton(
                    onPressed: saving || !accepted ? null : () => finish(),
                    child: Text(saving ? 'Saving…' : 'Done'),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
    if (channel != null && mounted) _choose(initial.id, channel);
  }
}
