import 'package:flutter/material.dart';

/// Small visual chip inside a full touch/keyboard target.
class CompactReactionChip extends StatelessWidget {
  final Widget label;
  final bool selected;
  final VoidCallback? onPressed;
  const CompactReactionChip({
    super.key,
    required this.label,
    required this.selected,
    this.onPressed,
  });
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      selected: selected,
      button: true,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(8),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          child: Align(
            widthFactor: 1,
            heightFactor: 1,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: selected ? colors.primary : colors.outlineVariant,
                ),
                color: selected
                    ? colors.primary.withValues(alpha: .12)
                    : colors.surfaceContainer,
              ),
              child: DefaultTextStyle.merge(
                style: const TextStyle(fontSize: 12, height: 1.15),
                child: label,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
