import 'package:flutter/material.dart';

class LoopEmojiPicker extends StatefulWidget {
  final bool embedded;
  final List<String> recent;
  final Map<String, int> usage;
  const LoopEmojiPicker({
    super.key,
    required this.recent,
    required this.usage,
    this.embedded = false,
  });

  @override
  State<LoopEmojiPicker> createState() => _LoopEmojiPickerState();
}

class _LoopEmojiPickerState extends State<LoopEmojiPicker> {
  static const _categories = <String, List<String>>{
    'Smileys': [
      '😀',
      '😃',
      '😄',
      '😁',
      '😆',
      '😅',
      '😂',
      '🤣',
      '🥹',
      '😊',
      '😇',
      '🙂',
      '🙃',
      '😉',
      '😍',
      '🥰',
      '😘',
      '😋',
      '😎',
      '🤓',
      '🧐',
      '🤔',
      '🤨',
      '😐',
      '😑',
      '😶',
      '🫠',
      '🙄',
      '😬',
      '😮',
      '😴',
      '🥳',
      '😭',
      '😡',
      '🤯',
      '😱',
      '🫡',
      '🤝',
    ],
    'People': [
      '👋',
      '🤚',
      '🖐️',
      '✋',
      '🖖',
      '🫱',
      '🫲',
      '👌',
      '🤌',
      '🤏',
      '✌️',
      '🤞',
      '🫰',
      '🤟',
      '🤘',
      '🤙',
      '👈',
      '👉',
      '👆',
      '👇',
      '☝️',
      '👍',
      '👎',
      '✊',
      '👊',
      '👏',
      '🙌',
      '🫶',
      '🙏',
      '💪',
      '🧠',
      '👀',
    ],
    'Nature': [
      '🐶',
      '🐱',
      '🐭',
      '🐹',
      '🐰',
      '🦊',
      '🐻',
      '🐼',
      '🐨',
      '🐯',
      '🦁',
      '🐮',
      '🐷',
      '🐸',
      '🐵',
      '🐔',
      '🐧',
      '🐦',
      '🦄',
      '🐝',
      '🦋',
      '🌱',
      '🌴',
      '🌵',
      '🍀',
      '🌈',
      '⭐',
      '🌙',
      '☀️',
      '🔥',
      '🌊',
      '🌍',
    ],
    'Food': [
      '🍏',
      '🍎',
      '🍊',
      '🍋',
      '🍉',
      '🍇',
      '🍓',
      '🫐',
      '🍒',
      '🥭',
      '🍍',
      '🥥',
      '🥑',
      '🍕',
      '🍔',
      '🍟',
      '🌮',
      '🍿',
      '🍩',
      '🍪',
      '🎂',
      '🍫',
      '☕',
      '🧋',
      '🥤',
      '🍽️',
    ],
    'Activity': [
      '⚽',
      '🏀',
      '🏈',
      '⚾',
      '🎾',
      '🏐',
      '🎱',
      '🏓',
      '🏸',
      '🥊',
      '🎮',
      '🎯',
      '🎨',
      '🎸',
      '🎧',
      '🎤',
      '🎬',
      '🏆',
      '🥇',
      '🚀',
      '✈️',
      '🚗',
      '🏖️',
      '⛺',
      '🎉',
      '🎊',
    ],
    'Objects': [
      '⌚',
      '📱',
      '💻',
      '⌨️',
      '🖥️',
      '📷',
      '📺',
      '🔋',
      '💡',
      '🔦',
      '📚',
      '✏️',
      '📝',
      '📌',
      '📎',
      '🔒',
      '🔑',
      '🛡️',
      '🔔',
      '🎁',
      '💬',
      '❤️',
      '💚',
      '💙',
      '💜',
      '🖤',
    ],
    'Symbols': [
      '✅',
      '❌',
      '⚠️',
      '❓',
      '❗',
      '💯',
      '♻️',
      '➕',
      '➖',
      '➗',
      '✖️',
      '♾️',
      '🔴',
      '🟠',
      '🟡',
      '🟢',
      '🔵',
      '🟣',
      '⚫',
      '⚪',
      '▶️',
      '⏸️',
      '⏭️',
      '🔁',
      '🔀',
      '🔝',
    ],
  };
  static const _tones = ['', '🏻', '🏼', '🏽', '🏾', '🏿'];
  static const _keywords = <String, List<String>>{
    'happy smile laugh funny': ['😀', '😃', '😄', '😂', '🤣', '😊'],
    'sad cry tears': ['🥹', '😭'],
    'love heart': ['😍', '🥰', '❤️', '💚', '💙', '💜', '🖤', '🫶'],
    'fire hot': ['🔥'],
    'thumb yes like': ['👍'],
    'thumb no dislike': ['👎'],
    'eyes look watch': ['👀'],
    'cat animal': ['🐱'],
    'dog animal': ['🐶'],
    'food burger pizza': ['🍔', '🍕', '🍟'],
    'football soccer sport': ['⚽', '🏈'],
    'basketball sport': ['🏀'],
    'car travel road trip': ['🚗', '✈️', '🏖️'],
    'game gaming controller': ['🎮'],
    'rocket space': ['🚀'],
    'party celebrate': ['🥳', '🎉', '🎊'],
    'check done correct': ['✅'],
    'warning alert': ['⚠️', '❗'],
  };
  static const _toneable = <String>{
    '👋',
    '🤚',
    '🖐️',
    '✋',
    '🖖',
    '🫱',
    '🫲',
    '👌',
    '🤌',
    '🤏',
    '✌️',
    '🤞',
    '🫰',
    '🤟',
    '🤘',
    '🤙',
    '👈',
    '👉',
    '👆',
    '👇',
    '☝️',
    '👍',
    '👎',
    '✊',
    '👊',
    '👏',
    '🙌',
    '🫶',
    '🙏',
    '💪',
  };

  final _search = TextEditingController();
  String _category = 'Smileys';
  String _tone = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<String> get _items {
    final query = _search.text.trim().toLowerCase();
    Iterable<String> values;
    if (query.isNotEmpty) {
      values = {
        ..._categories.entries
            .where(
              (entry) =>
                  entry.key.toLowerCase().contains(query) || query == 'emoji',
            )
            .expand((entry) => entry.value),
        ..._keywords.entries
            .where(
              (entry) =>
                  entry.key.split(' ').any((word) => word.contains(query)),
            )
            .expand((entry) => entry.value),
      };
    } else if (_category == 'Recent') {
      values = widget.recent;
    } else if (_category == 'Frequent') {
      final recent = widget.usage.keys.toList()
        ..sort(
          (a, b) => (widget.usage[b] ?? 0).compareTo(widget.usage[a] ?? 0),
        );
      values = recent;
    } else {
      values = _categories[_category]!;
    }
    return values.map((emoji) => _applyTone(emoji)).toSet().toList();
  }

  String _applyTone(String emoji) =>
      _tone.isNotEmpty && _toneable.contains(emoji)
      ? '${emoji.replaceAll('\uFE0F', '')}$_tone'
      : emoji;

  @override
  Widget build(BuildContext context) =>
      widget.embedded ? _content(context) : Dialog(child: _content(context));

  Widget _content(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 520, maxHeight: 620),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Emoji',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
                ),
              ),
              IconButton(
                tooltip: 'Close',
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
          TextField(
            controller: _search,
            autofocus: true,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search_rounded),
              hintText: 'Search emoji',
            ),
          ),
          const SizedBox(height: 10),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                if (widget.recent.isNotEmpty)
                  _categoryButton('Recent', Icons.history_rounded),
                if (widget.usage.isNotEmpty)
                  _categoryButton('Frequent', Icons.star_outline_rounded),
                for (final entry in const {
                  'Smileys': Icons.sentiment_satisfied_alt_rounded,
                  'People': Icons.pan_tool_alt_outlined,
                  'Nature': Icons.park_outlined,
                  'Food': Icons.lunch_dining_outlined,
                  'Activity': Icons.sports_basketball_outlined,
                  'Objects': Icons.lightbulb_outline_rounded,
                  'Symbols': Icons.category_outlined,
                }.entries)
                  _categoryButton(entry.key, entry.value),
              ],
            ),
          ),
          SizedBox(
            height: 42,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  const Text('Skin tone', style: TextStyle(fontSize: 12)),
                  const SizedBox(width: 8),
                  for (final tone in _tones)
                    IconButton(
                      tooltip: tone.isEmpty ? 'Default tone' : 'Skin tone',
                      isSelected: _tone == tone,
                      onPressed: () => setState(() => _tone = tone),
                      icon: Text(tone.isEmpty ? '👋' : '👋$tone'),
                    ),
                ],
              ),
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _items.isEmpty
                ? const Center(child: Text('No matching emoji'))
                : GridView.builder(
                    padding: const EdgeInsets.only(top: 8),
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 54,
                          mainAxisSpacing: 4,
                          crossAxisSpacing: 4,
                        ),
                    itemCount: _items.length,
                    itemBuilder: (_, index) => InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => Navigator.pop(context, _items[index]),
                      child: Center(
                        child: Text(
                          _items[index],
                          style: const TextStyle(fontSize: 27),
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    ),
  );

  Widget _categoryButton(String id, IconData icon) => IconButton(
    tooltip: id,
    isSelected: _category == id && _search.text.isEmpty,
    onPressed: () => setState(() {
      _category = id;
      _search.clear();
    }),
    icon: Icon(icon),
  );
}
