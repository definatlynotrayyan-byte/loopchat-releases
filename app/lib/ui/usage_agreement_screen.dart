import 'package:flutter/material.dart';
import '../core/usage_agreement.dart';

class UsageAgreementScreen extends StatefulWidget {
  final Future<void> Function() onAccept;
  const UsageAgreementScreen({super.key, required this.onAccept});

  @override
  State<UsageAgreementScreen> createState() => _UsageAgreementScreenState();
}

class _UsageAgreementScreenState extends State<UsageAgreementScreen> {
  bool _confirmed = false, _saving = false, _declined = false;
  String? _error;

  Future<void> _accept() async {
    if (!_confirmed || _saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onAccept();
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Acceptance could not be saved. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.all(20),
                child: Text(
                  'Before you connect',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
              ),
              Expanded(
                child: ListView(
                  key: const Key('agreementScroll'),
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                  children: [
                    const SelectableText(
                      usageAgreementText,
                      style: TextStyle(height: 1.5),
                    ),
                    const SizedBox(height: 20),
                    CheckboxListTile(
                      key: const Key('agreementConfirm'),
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: _confirmed,
                      onChanged: _saving
                          ? null
                          : (v) => setState(() {
                              _confirmed = v ?? false;
                              _declined = false;
                            }),
                      title: const Text(
                        'I have read and agree to these test-build terms.',
                      ),
                    ),
                    if (_declined)
                      const Text(
                        'You have not accepted. Nearby features remain off. You can close LoopChat or reconsider below.',
                      ),
                    if (_error != null) Text(_error!),
                    const SizedBox(height: 12),
                    FilledButton(
                      key: const Key('agreementAccept'),
                      onPressed: _confirmed && !_saving ? _accept : null,
                      child: Text(_saving ? 'Saving…' : 'Accept and continue'),
                    ),
                    const SizedBox(height: 8),
                    TextButton(
                      key: const Key('agreementDecline'),
                      onPressed: _saving
                          ? null
                          : () => setState(() {
                              _confirmed = false;
                              _declined = true;
                            }),
                      child: const Text('Decline'),
                    ),
                    const Text(
                      'Android wireless permissions are requested separately when you use Add Friend.',
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
