import 'package:flutter/material.dart';
import '../controller.dart';

class CreateGroupForm extends StatefulWidget {
  final LoopController controller;
  final VoidCallback onCreated;
  const CreateGroupForm({
    super.key,
    required this.controller,
    required this.onCreated,
  });
  @override
  State<CreateGroupForm> createState() => _CreateGroupFormState();
}

class _CreateGroupFormState extends State<CreateGroupForm> {
  final _name = TextEditingController();
  final _selected = <String>{};
  String? _nameError, _peopleError;
  bool _busy = false;
  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    setState(() {
      _nameError = _name.text.trim().isEmpty
          ? 'Oops, you forgot to name your group.'
          : _name.text.length > 48
          ? 'Keep your group name under 49 characters.'
          : null;
      _peopleError = _selected.isEmpty
          ? 'Bring a friend! Choose at least one person.'
          : _selected.length > 14
          ? 'Group chats fit 15 people, including you.'
          : null;
    });
    if (_nameError != null || _peopleError != null) return;
    setState(() => _busy = true);
    try {
      await widget.controller.createGroup(_name.text, _selected.toList());
      if (mounted) widget.onCreated();
    } catch (_) {
      if (mounted) {
        setState(
          () => _peopleError =
              'Oops, we couldn’t create your group. Check your selected friends and try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final friends = c.store.friends.values
        .where((f) => !f.groupContact && !c.store.blocked.contains(f.id))
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _name,
          maxLength: 48,
          enabled: !_busy,
          onChanged: (_) {
            if (_nameError != null) setState(() => _nameError = null);
          },
          decoration: InputDecoration(
            labelText: 'Group name',
            errorText: _nameError,
            errorMaxLines: 3,
          ),
        ),
        const SizedBox(height: 12),
        Text('Friends · ${_selected.length + 1}/15 people'),
        const Text('You can invite up to 14 friends.'),
        if (_peopleError != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              _peopleError!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        if (friends.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text('Add a friend to start your group.'),
          ),
        for (final friend in friends)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(friend.name),
            value: _selected.contains(friend.id),
            onChanged: _busy
                ? null
                : (value) => setState(() {
                    if (value == true && _selected.length >= 14) {
                      _peopleError =
                          'Your group is full! That’s 15 people with you.';
                      return;
                    }
                    value == true
                        ? _selected.add(friend.id)
                        : _selected.remove(friend.id);
                    _peopleError = null;
                  }),
          ),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: _busy ? null : _create,
          child: Text(_busy ? 'Creating…' : 'Create group'),
        ),
      ],
    );
  }
}
