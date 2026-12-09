import 'package:flutter/material.dart';

import '../rag/services/walkin_ranker.dart';

/// One Walk-in result. Always shows the course, cuisine, time and the facts
/// the result matched on. [reason] is the optional BYOK reason line.
class WalkinResultTile extends StatelessWidget {
  final WalkinMatch match;
  final String courseLabel;
  final String? lastCookedLabel;
  final String? reason;
  final VoidCallback onTap;

  const WalkinResultTile({
    super.key,
    required this.match,
    required this.courseLabel,
    required this.onTap,
    this.lastCookedLabel,
    this.reason,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final result = match.result;
    final muted = theme.colorScheme.onSurfaceVariant;
    final cuisine = (result.cuisine == null || result.cuisine!.isEmpty)
        ? 'Cuisine not listed'
        : result.cuisine!;
    final time = (result.time == null || result.time!.isEmpty)
        ? 'Time not listed'
        : result.time!;

    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  courseLabel,
                  style: theme.textTheme.labelSmall?.copyWith(color: muted),
                ),
                if (lastCookedLabel != null && lastCookedLabel!.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Text('·', style: TextStyle(color: muted)),
                  const SizedBox(width: 8),
                  Text(
                    lastCookedLabel!,
                    style: theme.textTheme.labelSmall?.copyWith(color: muted),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 2),
            Text(
              result.name,
              style: theme.textTheme.bodyLarge?.copyWith(
                color: theme.colorScheme.onSurface,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              '$cuisine · $time',
              style: theme.textTheme.bodySmall?.copyWith(color: muted),
            ),
            const SizedBox(height: 2),
            Text(
              'Matched on: ${[...match.matchReasons, ...match.localReasons].join(', ')}',
              style: theme.textTheme.labelSmall?.copyWith(color: muted),
            ),
            if (reason != null) ...[
              const SizedBox(height: 4),
              Text(
                reason!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: muted,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ],
            Divider(
              height: 24,
              color: theme.colorScheme.outlineVariant,
            ),
          ],
        ),
      ),
    );
  }
}
