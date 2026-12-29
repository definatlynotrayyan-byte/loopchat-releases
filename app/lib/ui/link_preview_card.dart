import 'package:flutter/material.dart';
import '../platform/link_previews.dart';
import '../platform/external_links.dart';

class LinkPreviewCard extends StatefulWidget {
  final String address;
  const LinkPreviewCard(this.address, {super.key});
  @override
  State<LinkPreviewCard> createState() => _LinkPreviewCardState();
}

class _LinkPreviewCardState extends State<LinkPreviewCard> {
  LinkPreview? preview;
  bool loading = false;
  String? error;
  Future<void> load() async {
    final host = Uri.parse(widget.address).host;
    final consent = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Load website preview?'),
        content: Text(
          'LoopChat will contact $host directly. The website can see your network address. No chat text is sent. Private-network destinations are blocked.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Load preview'),
          ),
        ],
      ),
    );
    if (consent != true || !mounted) return;
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final value = await LinkPreviews().load(widget.address);
      if (mounted) setState(() => preview = value);
    } catch (_) {
      if (mounted) {
        setState(() => error = 'This site didn’t share a preview. Try again.');
      }
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final host = Uri.parse(widget.address).host;
    if (preview == null) {
      return Align(
        alignment: Alignment.centerLeft,
        child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            TextButton.icon(
              onPressed: loading ? null : load,
              icon: const Icon(Icons.link_rounded, size: 16),
              label: Text(
                loading ? 'Loading preview…' : error ?? 'Preview $host',
                style: const TextStyle(fontSize: 12),
              ),
            ),
            if (error != null)
              TextButton.icon(
                onPressed: () => ExternalLinks.open(widget.address),
                icon: const Icon(Icons.open_in_new, size: 16),
                label: const Text('Open link'),
              ),
          ],
        ),
      );
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 440),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                preview!.url.host,
                style: Theme.of(context).textTheme.labelSmall,
              ),
              const SizedBox(height: 5),
              Text(
                preview!.title,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              if (preview!.description.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 5),
                  child: Text(
                    preview!.description,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              TextButton.icon(
                onPressed: () => ExternalLinks.open(preview!.url.toString()),
                icon: const Icon(Icons.open_in_new, size: 16),
                label: const Text('Open original'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
