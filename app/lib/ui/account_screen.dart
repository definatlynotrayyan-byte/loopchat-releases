import 'package:flutter/material.dart';
import 'loopchat_app.dart';
import '../core/usage_agreement.dart';

class AccountScreen extends StatefulWidget {
  final String? username;
  final bool passwordProtected;
  final bool online;
  final Future<void> Function(String username, String password) onSubmit;
  final Future<void> Function(String username, String password)? onLogin;
  final Future<void> Function(String username, String password, bool backup)?
  onCreate;
  const AccountScreen({
    super.key,
    this.username,
    this.passwordProtected = true,
    this.online = true,
    required this.onSubmit,
    this.onLogin,
    this.onCreate,
  });
  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  final _username = TextEditingController(),
      _password = TextEditingController(),
      _confirm = TextEditingController();
  bool _busy = false, _show = false, _loginSelected = false;
  bool _agreement = false;
  String? _error;
  bool get creating => widget.username == null && !_loginSelected;
  @override
  void initState() {
    super.initState();
    _username.text = widget.username ?? '';
  }

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    if (creating && widget.onCreate != null && !_agreement) {
      setState(
        () => _error =
            'Read and accept the usage agreement before registering your handle.',
      );
      return;
    }
    final password = _password.text;
    if (creating && (password.length < 10 || password != _confirm.text)) {
      setState(
        () => _error =
            'Use at least 10 characters and enter the same password twice.',
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (creating && widget.onCreate != null) {
        await widget.onCreate!(_username.text, password, true);
      } else if (!creating && widget.onLogin != null) {
        await widget.onLogin!(_username.text, password);
      } else {
        await widget.onSubmit(_username.text, password);
      }
      if (mounted) {
        _password.clear();
        _confirm.clear();
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error
              .toString()
              .replaceFirst('FormatException: ', '')
              .replaceFirst('Bad state: ', ''),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: loopTheme(false),
    home: Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Align(
                    alignment: Alignment.centerLeft,
                    child: Icon(Icons.all_inclusive, size: 46, color: mint),
                  ),
                  const SizedBox(height: 24),
                  Text(
                    creating ? 'Create an account' : 'Log in',
                    style: const TextStyle(
                      fontSize: 30,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -1,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    creating
                        ? !widget.online ? 'Create a local account for nearby chat. This build has no online recovery.' : 'Reserve a unique online handle. Internet is needed to register; your saved account and chats remain available offline.'
                        : widget.username == null
                        ? !widget.online ? 'No local account yet. Choose Create account to start.' : 'Sign in to your saved LoopChat account with your username and password. Your encrypted data restores from its last completed online save.'
                        : 'Log in to @${widget.username}. No internet required.',
                  ),
                  const SizedBox(height: 28),
                  if (widget.username == null && widget.onLogin != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 20),
                      child: SegmentedButton<bool>(
                        key: const Key('accountModeSwitch'),
                        segments: const [
                          ButtonSegment(
                            value: true,
                            label: Text('Create account'),
                          ),
                          ButtonSegment(value: false, label: Text('Log in')),
                        ],
                        selected: {creating},
                        onSelectionChanged: _busy
                            ? null
                            : (selected) => setState(() {
                                _loginSelected = !selected.single;
                                _error = null;
                                _password.clear();
                                _confirm.clear();
                              }),
                      ),
                    ),
                  TextField(
                    key: const Key('accountUsername'),
                    controller: _username,
                    enabled: !_busy,
                    maxLength: 24,
                    autocorrect: false,
                    decoration: const InputDecoration(
                      labelText: 'Username',
                      prefixText: '@',
                    ),
                  ),
                  if (!creating && !widget.passwordProtected)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Text(
                        'Anyone using this unlocked device can open a username-only account. Add a password in Account & sign-in to enable recovery after reinstalling.',
                      ),
                    ),
                  if (creating || (!creating && widget.passwordProtected)) ...[
                    TextField(
                      key: const Key('accountPassword'),
                      controller: _password,
                      obscureText: !_show,
                      enabled: !_busy,
                      autocorrect: false,
                      enableSuggestions: false,
                      maxLength: 256,
                      decoration: InputDecoration(
                        labelText: 'Password',
                        suffixIcon: IconButton(
                          tooltip: _show ? 'Hide password' : 'Show password',
                          onPressed: () => setState(() => _show = !_show),
                          icon: Icon(
                            _show ? Icons.visibility_off : Icons.visibility,
                          ),
                        ),
                      ),
                    ),
                    if (creating)
                      TextField(
                        key: const Key('accountConfirm'),
                        controller: _confirm,
                        obscureText: true,
                        enabled: !_busy,
                        autocorrect: false,
                        enableSuggestions: false,
                        decoration: const InputDecoration(
                          labelText: 'Confirm password',
                        ),
                      ),
                    const SizedBox(height: 12),
                    const Text(
                      'Your password is never saved or sent. There is no password recovery for offline accounts.',
                    ),
                  ],
                  const SizedBox(height: 20),
                  if (creating && widget.onCreate != null && widget.online)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 12),
                      child: Text(
                        'Your account is saved online automatically, encrypted with your password. This lets you log in after reinstalling or moving to another device. Your password and readable private keys stay on this device.',
                      ),
                    ),
                  if (creating && widget.onCreate != null) ...[
                    Builder(
                      builder: (dialogContext) => TextButton(
                        onPressed: () => showDialog<void>(
                          context: dialogContext,
                          builder: (dc) => AlertDialog(
                            title: const Text('LoopChat usage agreement'),
                            content: const SizedBox(
                              width: 600,
                              height: 400,
                              child: SingleChildScrollView(
                                child: SelectableText(usageAgreementText),
                              ),
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(dc),
                                child: const Text('Close'),
                              ),
                            ],
                          ),
                        ),
                        child: const Text('Read usage agreement'),
                      ),
                    ),
                    CheckboxListTile(
                      key: const Key('signupAgreement'),
                      contentPadding: EdgeInsets.zero,
                      value: _agreement,
                      onChanged: _busy
                          ? null
                          : (value) =>
                                setState(() => _agreement = value ?? false),
                      title: const Text(
                        'I have read and accept the usage agreement',
                      ),
                      subtitle: Text(!widget.online ? 'Save this profile on this device.' : 'Register my handle and public identity certificate with LoopChat. Passwords stay on this device.',
                      ),
                    ),
                  ],
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Text(
                        _error!,
                        style: const TextStyle(color: Colors.redAccent),
                      ),
                    ),
                  FilledButton(
                    onPressed: _busy ? null : _submit,
                    child: Text(
                      _busy
                          ? 'Opening your account…'
                          : creating
                          ? 'Create account'
                          : 'Log in',
                    ),
                  ),
                  const SizedBox(height: 14),
                  if (!creating)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 12),
                      child: Text(
                        'Forgot your password? On a device where you are still signed in, open Account & sign-in to set a new one.',
                      ),
                    ),
                  const Text(
                    'You stay signed in until you choose Log out. Password accounts save encrypted recovery data automatically after agreement acceptance. Check Account & sign-in for the last successful save.',
                    style: TextStyle(fontSize: 12, color: Colors.white60),
                  ),
                  const SizedBox(height: 24),
                  const Divider(),
                  const SizedBox(height: 10),
                  const Row(
                    children: [
                      Icon(Icons.mail_outline, size: 18),
                      SizedBox(width: 8),
                      Expanded(child: Text('Google sign-in · not configured')),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Google sign-in and global email search will need an online service. LoopChat never asks for your Gmail password.',
                    style: TextStyle(fontSize: 12, color: Colors.white60),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
