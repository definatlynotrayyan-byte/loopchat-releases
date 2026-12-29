import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../core/message_receipts.dart';

/// Its slot belongs to the row layout, never to the floating action toolbar.
class MessageReceipt extends StatelessWidget {
  final MessageReceiptScope scope;
  final VoidCallback onDetails;
  const MessageReceipt({
    super.key,
    required this.scope,
    required this.onDetails,
  });
  @override
  Widget build(BuildContext context) {
    final state = scope.state;
    final touch =
        {
          TargetPlatform.android,
          TargetPlatform.iOS,
        }.contains(Theme.of(context).platform) ||
        MediaQuery.sizeOf(context).width < 820;
    final colors = Theme.of(context).colorScheme;
    final icon = switch (state) {
      ReceiptState.queued => Icons.schedule_rounded,
      ReceiptState.sending => Icons.more_horiz,
      ReceiptState.failed => Icons.error_outline,
      ReceiptState.sent => Icons.check,
      ReceiptState.delivered || ReceiptState.seen => Icons.done_all,
    };
    return Semantics(
      button: true,
      label:
          '${state.name}. Message info for ${scope.messages.length} messages',
      child: Tooltip(
        message: 'Message info · ${state.name}',
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.enter): onDetails,
            const SingleActivator(LogicalKeyboardKey.space): onDetails,
          },
          child: Focus(
            child: InkResponse(
              onTap: touch ? onDetails : null,
              onDoubleTap: onDetails,
              onSecondaryTap: onDetails,
              radius: 20,
              child: SizedBox(
                key: const ValueKey('message-receipt-slot'),
                width: 36,
                height: 36,
                child: Icon(
                  icon,
                  size: 17,
                  color: state == ReceiptState.seen
                      ? const Color(0xff51a9ff)
                      : state == ReceiptState.failed
                      ? colors.error
                      : colors.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class ReceiptDetails extends StatelessWidget {
  final MessageReceiptScope scope;
  final String Function(String) name;
  final ValueChanged<String> openProfile;
  const ReceiptDetails({
    super.key,
    required this.scope,
    required this.name,
    required this.openProfile,
  });
  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        '${scope.messages.length} messages in this visible block. Checks turn blue only after every recipient has read every message.',
      ),
      for (var i = 0; i < scope.messages.length; i++) ...[
        if (scope.messages.length > 1)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text('Message ${i + 1}'),
          ),
        for (final e in scope.entries.where(
          (e) => e.message == scope.messages[i],
        ))
          ListTile(
            leading: const Icon(Icons.account_circle_outlined),
            title: Text(name(e.recipient)),
            subtitle: Text(
              '${e.state.name}${(e.seenAt ?? e.deliveredAt) == null ? '' : ' · ${DateTime.fromMillisecondsSinceEpoch((e.seenAt ?? e.deliveredAt)!).toLocal()}'}',
            ),
            onTap: () => openProfile(e.recipient),
          ),
      ],
      if (scope.entries.isEmpty)
        Text(
          scope.unresolved.isNotEmpty
              ? 'Authenticated recipient status is not available yet.'
              : 'No other recipients for this message.',
        ),
    ],
  );
}
