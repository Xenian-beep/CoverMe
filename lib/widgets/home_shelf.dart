import 'package:flutter/material.dart';

import '../models/series.dart';
import 'cover_image.dart';

// One card on a Home shelf: a series plus what to print on and under its cover.
class ShelfItem {
  final Series series;

  // On the cover, bottom left: where I am, or the newest chapter.
  final String badge;

  // On the cover, top right: "NEW", "+3". Empty means none.
  final String chip;

  // Under the title: the site, or what's waiting.
  final String caption;

  // 0 to 1, drawn along the cover's bottom edge. Null means no bar.
  final double? progress;

  const ShelfItem(
    this.series, {
    this.badge = '',
    this.chip = '',
    this.caption = '',
    this.progress,
  });
}

// A titled horizontal row of covers. Home uses it three times: Continue reading, New chapters and Favourites. Draws nothing when [items] is empty.
class HomeShelf extends StatelessWidget {
  final String title;
  final List<ShelfItem> items;
  final ValueChanged<Series> onOpen;
  final ValueChanged<Series> onLongPress;

  // Null hides the "See all" button.
  final VoidCallback? onSeeAll;

  static const double _coverWidth = 100;
  static const double _coverHeight = 140;
  static const int _maxShown = 12;

  const HomeShelf({
    super.key,
    required this.title,
    required this.items,
    required this.onOpen,
    required this.onLongPress,
    this.onSeeAll,
  });

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();

    final cs = Theme.of(context).colorScheme;
    final shown = items.take(_maxShown).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(16, 4, onSeeAll == null ? 16 : 8, 0),
          child: SizedBox(
            height: 40,
            child: Row(
              children: [
                Text(
                  title,
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(width: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: cs.primaryContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '${items.length}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: cs.onPrimaryContainer,
                    ),
                  ),
                ),
                const Spacer(),
                if (onSeeAll != null)
                  TextButton(onPressed: onSeeAll, child: const Text('See all')),
              ],
            ),
          ),
        ),
        SizedBox(
          height: 212,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            itemCount: shown.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (context, i) => _card(context, shown[i], cs),
          ),
        ),
        const SizedBox(height: 8),
      ],
    );
  }

  Widget _pill(String text, Color background, Color foreground) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          text,
          style: TextStyle(
            color: foreground,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
      );

  Widget _card(BuildContext context, ShelfItem item, ColorScheme cs) {
    final s = item.series;

    return GestureDetector(
      onTap: () => onOpen(s),
      onLongPress: () => onLongPress(s),
      child: SizedBox(
        width: _coverWidth,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Stack(
              children: [
                CoverImage(
                  url: s.coverUrl,
                  sourceSite: s.sourceSite,
                  width: _coverWidth,
                  height: _coverHeight,
                  radius: 12,
                ),
                if (item.chip.isNotEmpty)
                  Positioned(
                    top: 6,
                    right: 6,
                    child: _pill(item.chip, cs.error, cs.onError),
                  ),
                if (item.badge.isNotEmpty)
                  Positioned(
                    left: 6,
                    bottom: item.progress != null ? 10 : 6,
                    child: _pill(item.badge, cs.primary, cs.onPrimary),
                  ),
                if (item.progress != null)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: ClipRRect(
                      borderRadius: const BorderRadius.vertical(
                        bottom: Radius.circular(12),
                      ),
                      child: LinearProgressIndicator(
                        value: item.progress,
                        minHeight: 4,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              s.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                height: 1.2,
              ),
            ),
            if (item.caption.isNotEmpty)
              Text(
                item.caption,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant),
              ),
          ],
        ),
      ),
    );
  }
}