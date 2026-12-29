import 'package:flutter/material.dart';
import '../core/alert_policy.dart';
import '../core/models.dart';

String replySnippet(
  ChatMessage? message, {
  required String Function(String) user,
  required String Function(String) role,
}) {
  if (message == null) return 'Original message unavailable';
  if (message.deletedAt != null) return 'Deleted message';
  final text = message.text.isNotEmpty
      ? message.text
      : message.file?.voiceRecording == true
      ? 'Voice message'
      : message.file?.name ??
            (message.gif != null
                ? 'GIF'
                : message.media != null
                ? 'Photo / video'
                : 'Message');
  return mentionPreview(
    text,
    user: user,
    role: role,
  ).replaceAll(RegExp(r'\s+'), ' ');
}

class ChatReplyPreview extends StatelessWidget {
  final String? author;
  final String text;
  final Widget? avatar;
  final VoidCallback? onTap;
  const ChatReplyPreview({
    super.key,
    required this.text,
    this.author,
    this.avatar,
    this.onTap,
  });
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(3),
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 24),
      child: Row(
        children: [
          if (avatar != null) ...[
            SizedBox(width: 18, height: 18, child: avatar),
            const SizedBox(width: 5),
          ],
          Flexible(
            child: Text.rich(
              TextSpan(
                children: [
                  if (author != null)
                    TextSpan(
                      text: '@$author ',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  TextSpan(text: text),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class ReplyConnector extends CustomPainter {
  final Color color;
  ReplyConnector(this.color);
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(19, size.height)
      ..lineTo(19, 14)
      ..quadraticBezierTo(19, 10, 23, 10)
      ..lineTo(size.width - 5, 10);
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(ReplyConnector oldDelegate) => oldDelegate.color != color;
}
