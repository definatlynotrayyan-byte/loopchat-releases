import 'dart:async';
import 'package:flutter/material.dart';
import '../core/server_branding.dart';
import 'problem_feedback.dart';

typedef DirectoryCall =
    Future<Map<String, dynamic>> Function(String, Map<String, dynamic>);

Future<Map<String, dynamic>?> showServerDiscovery(
  BuildContext context,
  DirectoryCall call,
) => showDialog<Map<String, dynamic>>(
  context: context,
  builder: (_) => _Discovery(call: call),
);

class _Discovery extends StatefulWidget {
  final DirectoryCall call;
  const _Discovery({required this.call});
  @override
  State<_Discovery> createState() => _DiscoveryState();
}

class _DiscoveryState extends State<_Discovery> {
  final search = TextEditingController();
  final rows = <Map<String, dynamic>>[];
  Timer? timer;
  var category = '',
      sort = 'active',
      loading = true,
      more = false,
      generation = 0;
  String? error;
  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    timer?.cancel();
    search.dispose();
    super.dispose();
  }

  Future<void> _load({bool next = false}) async {
    final request = ++generation, offset = next ? rows.length : 0;
    setState(() {
      loading = true;
      error = null;
      if (!next) rows.clear();
    });
    try {
      final result = await widget.call('discover', {
        'query': search.text.trim(),
        'category': category,
        'sort': sort,
        'offset': offset,
      });
      if (!mounted || request != generation) return;
      if (result['servers'] is! List || result['servers'].length > 20) {
        throw const FormatException('Invalid directory response');
      }
      setState(() {
        rows.addAll(
          (result['servers'] as List).map((v) => Map<String, dynamic>.from(v)),
        );
        more = result['more'] == true;
        loading = false;
      });
    } catch (e) {
      if (mounted && request == generation) {
        setState(() {
          error = friendlyProblem(e.toString());
          loading = false;
        });
      }
    }
  }

  Future<void> _report(Map<String, dynamic> row) async {
    var reason = '';
    final okay = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Report server listing'),
        content: TextField(
          maxLength: 500,
          onChanged: (v) => reason = v,
          decoration: const InputDecoration(
            labelText: 'What is wrong with this listing?',
            helperText: 'The server owner can review your report.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Send report'),
          ),
        ],
      ),
    );
    if (okay != true || !mounted) return;
    try {
      await widget.call('discovery-report', {
        'server': row['id'],
        'reason': reason,
      });
      if (mounted) {
        setState(() => error = 'Report saved for the server owner to review.');
      }
    } catch (e) {
      if (mounted) setState(() => error = friendlyProblem(e.toString()));
    }
  }

  Future<void> _hide(Map<String, dynamic> row) async {
    try {
      await widget.call('discovery-hide', {
        'server': row['id'],
        'hidden': true,
      });
      if (mounted) {
        setState(() => rows.removeWhere((v) => v['id'] == row['id']));
      }
    } catch (e) {
      if (mounted) setState(() => error = friendlyProblem(e.toString()));
    }
  }

  @override
  Widget build(BuildContext context) => Dialog(
    insetPadding: const EdgeInsets.all(16),
    child: SizedBox(
      width: 880,
      height: 680,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Discover Servers',
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  tooltip: 'Close directory',
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            const Text(
              'Explore public communities. Private and unlisted servers stay out of search.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: search,
              maxLength: 80,
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Search names, descriptions and tags',
                counterText: '',
              ),
              onChanged: (_) {
                timer?.cancel();
                timer = Timer(const Duration(milliseconds: 250), _load);
              },
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                DropdownButton<String>(
                  value: category,
                  items: [
                    for (final c in [
                      '',
                      'gaming',
                      'development',
                      'art',
                      'study',
                      'friends',
                      'other',
                    ])
                      DropdownMenuItem(
                        value: c,
                        child: Text(c.isEmpty ? 'All categories' : c),
                      ),
                  ],
                  onChanged: (v) {
                    category = v!;
                    _load();
                  },
                ),
                DropdownButton<String>(
                  value: sort,
                  items: const [
                    DropdownMenuItem(
                      value: 'active',
                      child: Text('Recently active'),
                    ),
                    DropdownMenuItem(value: 'new', child: Text('New')),
                    DropdownMenuItem(
                      value: 'members',
                      child: Text('Most members'),
                    ),
                    DropdownMenuItem(value: 'name', child: Text('Name')),
                  ],
                  onChanged: (v) {
                    sort = v!;
                    _load();
                  },
                ),
              ],
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            Expanded(
              child: loading && rows.isEmpty
                  ? const Center(child: CircularProgressIndicator())
                  : rows.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            error == null
                                ? 'No matching public servers yet.'
                                : 'Could not load the directory.',
                          ),
                          TextButton(
                            onPressed: _load,
                            child: const Text('Try again'),
                          ),
                        ],
                      ),
                    )
                  : ListView.builder(
                      itemCount: rows.length + (more ? 1 : 0),
                      itemBuilder: (ctx, i) {
                        if (i == rows.length) {
                          return TextButton(
                            onPressed: loading ? null : () => _load(next: true),
                            child: Text(loading ? 'Loading…' : 'Load more'),
                          );
                        }
                        final row = rows[i];
                        ServerBrandImage? icon;
                        try {
                          if (row['icon'] != null) {
                            icon = ServerBrandImage.fromJson(
                              row['icon'],
                              'icon',
                            );
                          }
                        } catch (_) {
                          /* Ignore invalid public image. */
                        }
                        return Card(
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  children: [
                                    CircleAvatar(
                                      child: icon == null
                                          ? const Icon(Icons.groups_outlined)
                                          : ClipOval(
                                              child: Image.memory(
                                                icon.bytes,
                                                width: 40,
                                                height: 40,
                                                cacheWidth: 80,
                                              ),
                                            ),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Text(
                                        row['name'],
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                    PopupMenuButton<String>(
                                      tooltip: 'Listing actions',
                                      onSelected: (v) => v == 'hide'
                                          ? _hide(row)
                                          : _report(row),
                                      itemBuilder: (_) => const [
                                        PopupMenuItem(
                                          value: 'hide',
                                          child: Text('Hide server'),
                                        ),
                                        PopupMenuItem(
                                          value: 'report',
                                          child: Text('Report listing'),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  row['description'],
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                Text(
                                  '${row['members']} members · ${row['category']}',
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                                if ((row['tags'] as List).isNotEmpty)
                                  Text(
                                    (row['tags'] as List)
                                        .map((v) => '#$v')
                                        .join(' '),
                                    maxLines: 2,
                                  ),
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: FilledButton(
                                    onPressed: () =>
                                        Navigator.pop(context, row),
                                    child: const Text('Review & join'),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    ),
  );
}
