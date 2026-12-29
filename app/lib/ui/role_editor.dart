import 'package:flutter/material.dart';
import '../core/communities.dart';
import 'color_picker.dart';
import 'problem_feedback.dart';

class RoleEditorDialog extends StatefulWidget {
  final CommunityServer server;
  final String role;
  final String actor;
  final Future<void> Function(String, Map<String, dynamic>) save;
  const RoleEditorDialog({
    super.key,
    required this.server,
    required this.role,
    required this.actor,
    required this.save,
  });
  @override
  State<RoleEditorDialog> createState() => _RoleEditorState();
}

class _RoleEditorState extends State<RoleEditorDialog> {
  final form = GlobalKey<FormState>();
  late final TextEditingController name, description, icon, position;
  late final Set<String> allow, deny;
  late int color;
  late bool mentionable, hoist;
  bool busy = false;
  String? error;
  static const permissions = [
    'view',
    'history',
    'send',
    'react',
    'upload',
    'voiceMessage',
    'createThread',
    'manageThread',
    'pin',
    'manageMessage',
    'mentionEveryone',
    'invite',
    'connect',
    'speak',
    'video',
    'screen',
    'soundboard',
    'move',
    'mute',
    'manageChannel',
    'manageRole',
    'manageServer',
    'kick',
    'ban',
    'timeout',
    'manageNickname',
    'audit',
  ];
  @override
  void initState() {
    super.initState();
    final r = widget.server.roles[widget.role] as Map? ?? {};
    name = TextEditingController(text: r['name'] ?? '');
    description = TextEditingController(text: r['description'] ?? '');
    icon = TextEditingController(text: r['icon'] ?? '');
    position = TextEditingController(text: '${r['position'] ?? 1}');
    color = r['color'] ?? 0xff69dbbd;
    allow = Set<String>.from(r['allow'] ?? ['view', 'history']);
    deny = Set<String>.from(r['deny'] ?? []);
    mentionable = r['mentionable'] == true;
    hoist = r['hoist'] == true;
  }

  @override
  void dispose() {
    name.dispose();
    description.dispose();
    icon.dispose();
    position.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!form.currentState!.validate()) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.save('role-set', {
        'role': widget.role,
        'name': name.text.trim(),
        'description': description.text.trim(),
        'icon': icon.text.trim(),
        'color': color,
        'position': widget.role == 'everyone' ? 0 : int.parse(position.text),
        'mentionable': mentionable,
        'hoist': hoist,
        'allow': allow.toList(),
        'deny': deny.toList(),
      });
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => error = friendlyProblem(e.toString()));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _delete() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this role?'),
        content: const Text(
          'Assignments and channel overrides for this role will be removed.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    setState(() => busy = true);
    try {
      await widget.save('role-delete', {'role': widget.role});
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => error = friendlyProblem(e.toString()));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      widget.server.roles.containsKey(widget.role)
          ? 'Edit role'
          : 'Create role',
    ),
    content: SizedBox(
      width: 480,
      child: SingleChildScrollView(
        child: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: name,
                maxLength: 48,
                decoration: const InputDecoration(labelText: 'Role name'),
                validator: (v) => v == null || v.trim().isEmpty
                    ? 'Oops, give your role a name.'
                    : null,
              ),
              TextFormField(
                controller: description,
                maxLength: 240,
                decoration: const InputDecoration(
                  labelText: 'Description (optional)',
                ),
              ),
              TextFormField(
                controller: icon,
                maxLength: 32,
                decoration: const InputDecoration(
                  labelText: 'Role icon (optional emoji)',
                ),
              ),
              ColorChoices(
                value: color,
                label: 'Role color',
                onChanged: (v) => setState(() => color = v),
              ),
              if (widget.role != 'everyone')
                TextFormField(
                  controller: position,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Hierarchy position',
                    helperText:
                        'Higher numbers outrank lower roles. You can only manage roles below yours.',
                  ),
                  validator: (v) {
                    final n = int.tryParse(v ?? '');
                    final maximum = widget.server.memberRank(widget.actor) - 1;
                    return n == null || n < 1 || n > maximum
                        ? 'Choose a position from 1 to $maximum, below your highest role.'
                        : null;
                  },
                ),
              SwitchListTile(
                title: const Text('Allow members to mention this role'),
                value: mentionable,
                onChanged: (v) => setState(() => mentionable = v),
              ),
              SwitchListTile(
                title: const Text('Show separately in member lists'),
                value: hoist,
                onChanged: (v) => setState(() => hoist = v),
              ),
              const Text(
                'Channel overrides apply after server roles. Deny wins within each layer.',
              ),
              for (final permission in permissions)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: DropdownButtonFormField<String>(
                    initialValue: deny.contains(permission)
                        ? 'deny'
                        : allow.contains(permission)
                        ? 'allow'
                        : 'inherit',
                    decoration: InputDecoration(
                      labelText: switch (permission) {
                        'timeout' => 'Timeout members',
                        'manageNickname' => 'Manage server nicknames',
                        _ => permission,
                      },
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: 'inherit',
                        child: Text('Inherit'),
                      ),
                      DropdownMenuItem(value: 'allow', child: Text('Allow')),
                      DropdownMenuItem(value: 'deny', child: Text('Deny')),
                    ],
                    onChanged: busy
                        ? null
                        : (v) => setState(() {
                            allow.remove(permission);
                            deny.remove(permission);
                            if (v == 'allow') allow.add(permission);
                            if (v == 'deny') deny.add(permission);
                          }),
                  ),
                ),
              if (error != null)
                Text(
                  error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
        ),
      ),
    ),
    actions: [
      if (widget.role != 'everyone' &&
          widget.server.roles.containsKey(widget.role))
        TextButton(
          onPressed: busy ? null : _delete,
          child: const Text('Delete role'),
        ),
      TextButton(
        onPressed: busy ? null : () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: busy ? null : _save,
        child: Text(busy ? 'Saving…' : 'Save'),
      ),
    ],
  );
}
