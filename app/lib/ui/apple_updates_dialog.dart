import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../platform/apple_updates.dart';
import '../platform/external_links.dart';

class AppleUpdatesDialog extends StatefulWidget {
  final AppleUpdates updater;
  const AppleUpdatesDialog({super.key, this.updater = const AppleUpdates()});
  @override
  State<AppleUpdatesDialog> createState() => _AppleUpdatesDialogState();
}

class _AppleUpdatesDialogState extends State<AppleUpdatesDialog> {
  AppleUpdateStatus? _status;
  String? _error;
  bool _busy = true;
  bool _sideStoreMissing = false;
  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    setState(() {
      _busy = true;
      _error = null;
      _sideStoreMissing = false;
    });
    try {
      final status = await widget.updater.inspect();
      if (mounted) setState(() => _status = status);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Couldn’t check the Apple update channel. Try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _open() async {
    final destination = _status?.destination;
    if (destination == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _sideStoreMissing = false;
    });
    try {
      await widget.updater.open(_status!);
    } on PlatformException catch (failure) {
      if (mounted) {
        setState(() {
          _sideStoreMissing = failure.code == 'sidestore_missing';
          _error = _sideStoreMissing
              ? 'Install SideStore on this iPhone once, then try again.'
              : 'Couldn’t open updates. Try again.';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'Couldn’t open Apple updates. Check your connection and try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('Update LoopChat'),
    content: SizedBox(
      width: 380,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_status?.version case final version?) ...[
            Text('Installed: $version'),
            const SizedBox(height: 12),
          ],
          if (_busy)
            const LinearProgressIndicator(
              semanticsLabel: 'Checking Apple updates',
            ),
          if (_status case final status?) Text(status.explanation),
          if (_error case final error?)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Close'),
      ),
      if (_status?.destination != null)
        FilledButton(
          onPressed: _busy ? null : _open,
          child: Text(_status!.action),
        )
      else
        TextButton(
          onPressed: _busy ? null : _check,
          child: const Text('Check again'),
        ),
      if (_sideStoreMissing)
        TextButton(
          onPressed: () => ExternalLinks.open(
            'https://docs.sidestore.io/docs/installation/install',
          ),
          child: const Text('SideStore setup'),
        ),
    ],
  );
}
