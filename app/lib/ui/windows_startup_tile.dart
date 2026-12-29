import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// OS preference, deliberately opt-in and independent of encrypted account
/// backups: restoring a backup must not change this computer's startup apps.
class WindowsStartupTile extends StatefulWidget {
  final bool notificationsEnabled;
  const WindowsStartupTile({super.key, required this.notificationsEnabled});
  static const channel = MethodChannel('dev.loopchat/background');
  @override
  State<WindowsStartupTile> createState() => _WindowsStartupTileState();
}

class _WindowsStartupTileState extends State<WindowsStartupTile> {
  bool? _enabled;
  bool _busy = false;
  String? _error;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final value = await WindowsStartupTile.channel.invokeMethod<bool>(
        'startup',
      );
      if (mounted) setState(() => _enabled = value);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'This Windows runner needs the latest update.');
      }
    }
  }

  Future<void> _set(bool enabled) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await WindowsStartupTile.channel.invokeMethod<void>(
        'setStartup',
        enabled,
      );
      if (mounted) setState(() => _enabled = enabled);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Windows could not save this setting. Try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => SwitchListTile(
    contentPadding: EdgeInsets.zero,
    title: const Text('Start LoopChat with Windows'),
    subtitle: Text(
      _error ??
          (!widget.notificationsEnabled && _enabled != true
              ? 'Enable message notifications to receive alerts after sign-in.'
              : 'Receive messages after sign-in with LoopChat in the tray.'),
    ),
    value: _enabled ?? false,
    onChanged:
        _enabled == null ||
            _busy ||
            !widget.notificationsEnabled && _enabled != true
        ? null
        : _set,
  );
}
