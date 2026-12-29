import 'package:flutter/material.dart';
import '../platform/android_update.dart';

class AndroidUpdateBar extends StatelessWidget {
  final AndroidUpdater updater;
  final Future<void> Function() saveData;
  const AndroidUpdateBar({
    super.key,
    required this.updater,
    required this.saveData,
  });
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: updater,
    builder: (_, _) => !updater.ready
        ? const SizedBox.shrink()
        : SafeArea(
            top: false,
            child: Material(
              color: Theme.of(context).colorScheme.surfaceContainerHigh,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 4,
                ),
                child: Row(
                  children: [
                    const Icon(Icons.system_update, size: 21),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'LoopChat ${updater.release!.version} is ready',
                        maxLines: 2,
                      ),
                    ),
                    TextButton(
                      onPressed: updater.installing || updater.busy
                          ? null
                          : () => updater.install(saveData),
                      child: const Text('Update'),
                    ),
                  ],
                ),
              ),
            ),
          ),
  );
}

class AndroidUpdatesDialog extends StatelessWidget {
  final AndroidUpdater updater;
  final Future<void> Function() saveData;
  const AndroidUpdatesDialog({
    super.key,
    required this.updater,
    required this.saveData,
  });
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: updater,
    builder: (_, _) => AlertDialog(
      title: const Text('LoopChat updates'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'New versions check and download automatically while LoopChat is open and online.',
            ),
            const SizedBox(height: 12),
            const Text(
              'Android asks you to confirm installation. Your account, chats and Favorites stay saved. No visits or manual APK sharing needed.',
            ),
            const SizedBox(height: 16),
            Text('Installed: ${updater.installedLabel}'),
            const SizedBox(height: 8),
            Text(updater.status),
            if (updater.busy) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(value: updater.progress),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        TextButton(
          onPressed: updater.busy || updater.installing
              ? null
              : () => updater.check(manual: true),
          child: const Text('Check now'),
        ),
        if (updater.ready)
          FilledButton(
            onPressed: updater.busy || updater.installing
                ? null
                : () => updater.install(saveData),
            child: const Text('Update'),
          ),
      ],
    ),
  );
}
