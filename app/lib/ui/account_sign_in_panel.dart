import 'package:flutter/material.dart';
import '../core/account.dart';
import 'problem_feedback.dart';

class AccountSignInPanel extends StatefulWidget {
  final String username, status;
  final AccountSyncState state;
  final Future<void> Function(String) enable;
  final Future<void> Function(String)? setPassword;
  final Future<void> Function()? sync;
  const AccountSignInPanel({
    super.key,
    required this.username,
    required this.status,
    required this.state,
    required this.enable,
    this.setPassword,
    this.sync,
  });

  @override
  State<AccountSignInPanel> createState() => _AccountSignInPanelState();
}

class _AccountSignInPanelState extends State<AccountSignInPanel> {
  final _password = TextEditingController(), _confirm = TextEditingController();
  bool _newPassword = false, _busy = false;
  String? _passwordError, _confirmError, _error;
  @override
  void dispose() {
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    setState(() {
      _passwordError = _password.text.length < 10 || _password.text.length > 256
          ? 'Use a password of 10–256 characters.'
          : null;
      _confirmError = _newPassword && _confirm.text != _password.text
          ? 'Oops, the passwords do not match.'
          : null;
      _error = null;
    });
    if (_passwordError != null || _confirmError != null) return;
    setState(() => _busy = true);
    try {
      await (_newPassword ? widget.setPassword! : widget.enable)(
        _password.text,
      );
      _password.clear();
      _confirm.clear();
      if (mounted) setState(() => _newPassword = false);
    } catch (error) {
      if (mounted) setState(() => _error = friendlyProblem(error.toString()));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        '@${widget.username}',
        style: Theme.of(context).textTheme.titleMedium,
      ),
      const SizedBox(height: 8),
      Text(widget.status, key: const Key('accountSyncStatus')),
      const SizedBox(height: 12),
      Text(
        _newPassword
            ? 'You are signed in on this device. Choose a new password for this same account. Your chats, friends and account keys stay with it. The new password works elsewhere after the online save finishes.'
            : 'Your account saves online automatically once sign-in is set up. Use the same username and password on another supported device. Your password and readable account keys stay private.',
      ),
      const SizedBox(height: 16),
      TextField(
        key: const Key('signInSetupPassword'),
        controller: _password,
        obscureText: true,
        enableSuggestions: false,
        autocorrect: false,
        enabled: !_busy,
        maxLength: 256,
        decoration: InputDecoration(
          labelText: _newPassword ? 'New password' : 'Account password',
          errorText: _passwordError,
        ),
      ),
      if (_newPassword)
        TextField(
          key: const Key('signInSetupConfirm'),
          controller: _confirm,
          obscureText: true,
          enableSuggestions: false,
          autocorrect: false,
          enabled: !_busy,
          maxLength: 256,
          decoration: InputDecoration(
            labelText: 'Confirm new password',
            errorText: _confirmError,
          ),
        ),
      if (_error != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(
            _error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
      FilledButton(
        key: const Key('saveAccountSignIn'),
        onPressed: _busy ? null : _submit,
        child: Text(
          _busy
              ? 'Saving your account…'
              : _newPassword
              ? 'Set new password and save'
              : 'Save account for sign-in',
        ),
      ),
      if (widget.setPassword != null)
        TextButton(
          key: const Key('setNewAccountPassword'),
          onPressed: _busy
              ? null
              : () => setState(() {
                  _newPassword = !_newPassword;
                  _password.clear();
                  _confirm.clear();
                  _passwordError = null;
                  _confirmError = null;
                  _error = null;
                }),
          child: Text(
            _newPassword
                ? 'Use my existing password'
                : 'Forgot password? Set a new one',
          ),
        ),
      if (widget.sync != null && widget.state != AccountSyncState.needsPassword)
        TextButton(
          onPressed: _busy
              ? null
              : () async {
                  setState(() {
                    _busy = true;
                    _error = null;
                  });
                  try {
                    await widget.sync!();
                  } catch (error) {
                    if (mounted) {
                      setState(
                        () => _error = friendlyProblem(error.toString()),
                      );
                    }
                  } finally {
                    if (mounted) setState(() => _busy = false);
                  }
                },
          child: const Text('Save latest changes now'),
        ),
      const SizedBox(height: 8),
      const Text(
        'Online saving uses free hosting with a 16 MB account limit. Keep this installation until the first save finishes. Use one active installation.',
        style: TextStyle(fontSize: 12),
      ),
    ],
  );
}

class AccountSignInNotice extends StatelessWidget {
  final AccountSyncState state;
  final VoidCallback onOpen;
  const AccountSignInNotice({
    super.key,
    required this.state,
    required this.onOpen,
  });
  @override
  Widget build(BuildContext context) {
    if (state != AccountSyncState.needsPassword &&
        state != AccountSyncState.retrying) {
      return const SizedBox.shrink();
    }
    return Material(
      color: Theme.of(context).colorScheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            const Icon(Icons.manage_accounts_outlined),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                state == AccountSyncState.needsPassword
                    ? 'Finish setting up sign-in so you can return on another device.'
                    : 'Your online account save needs attention. Your local chats are safe.',
              ),
            ),
            TextButton(
              onPressed: onOpen,
              child: const Text('Account & sign-in'),
            ),
          ],
        ),
      ),
    );
  }
}
