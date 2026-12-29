import 'package:flutter/material.dart';
import '../platform/windows_updater.dart';

class WindowsUpdatesDialog extends StatelessWidget {
  final WindowsUpdater updater;
  final Future<void> Function() saveAndExit, importArchive;
  const WindowsUpdatesDialog({
    super.key,
    required this.updater,
    required this.saveAndExit,
    required this.importArchive,
  });
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: updater,
    builder: (_, _) => AlertDialog(
      title: const Text('LoopChat updates'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Updates download automatically. Choose Update & restart when you’re ready. Your account, chats and desktop shortcut stay in place.',
              ),
              const SizedBox(height: 16),
              Text(updater.status),
              if (updater.busy || updater.installing) ...[
                const SizedBox(height: 12),
                LinearProgressIndicator(value: updater.progress),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: updater.installing ? null : importArchive,
          child: const Text('Import signed ZIP…'),
        ),
        TextButton(
          onPressed: updater.installing ? null : () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        TextButton(
          onPressed: updater.busy || updater.installing ? null : updater.check,
          child: const Text('Check now'),
        ),
        if (updater.ready)
          FilledButton(
            onPressed: updater.busy || updater.installing
                ? null
                : () => updater.install(saveAndExit),
            child: const Text('Update & restart'),
          ),
      ],
    ),
  );
}
