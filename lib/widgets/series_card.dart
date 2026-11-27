import 'package:flutter/material.dart';

import '../models/series.dart';
import '../services/scraper_service.dart';
import 'cover_image.dart';

// List-view card for a library series: cover, title, category and source,the latest chapter (highlighted when there's something new) and how far I've read.
class SeriesCard extends StatelessWidget {
  final Series series;
  final VoidCallback onFavouriteToggle;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  const SeriesCard({
    super.key,
    required this.series,
    required this.onFavouriteToggle,
    required this.onTap,
    this.onLongPress,
  });

  Widget _pill(BuildContext context, String label) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(label, style: const TextStyle(fontSize: 11)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final site = series.sourceSite.isEmpty
        ? ''
        : (ScraperService.getSiteConfig(series.sourceSite)?['displayName'] ??
                '')
            .toString();

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Stack(
                children: [
                  CoverImage(
                    url: series.coverUrl,
                    sourceSite: series.sourceSite,
                    width: 60,
                    height: 84,
                    radius: 8,
                  ),
                  if (series.hasUpdate)
                    Positioned(
                      top: 4,
                      left: 4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 5, vertical: 2),
                        decoration: BoxDecoration(
                          color: cs.error,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Text(
                          'NEW',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 9,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      series.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontWeight: FontWeight.w600, fontSize: 15),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        if (series.category.isNotEmpty)
                          _pill(context, series.category),
                        if (site.isNotEmpty) _pill(context, site),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text.rich(
                      TextSpan(
                        children: [
                          if (series.lastKnownChapter.isNotEmpty)
                            TextSpan(
                              text: 'Ch. ${series.lastKnownChapter}',
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                color: series.hasUpdate
                                    ? cs.primary
                                    : cs.onSurfaceVariant,
                              ),
                            ),
                          if (series.lastReadChapter.isNotEmpty)
                            TextSpan(
                              text:
                                  '${series.lastKnownChapter.isNotEmpty ? '  ·  ' : ''}read ${series.lastReadChapter}',
                              style: TextStyle(color: cs.onSurfaceVariant),
                            ),
                        ],
                      ),
                      style: const TextStyle(fontSize: 12),
                    ),
                  ],
                ),
              ),
              Column(
                children: [
                  IconButton(
                    icon: Icon(
                      series.isFavourite ? Icons.favorite : Icons.favorite_border,
                      color: series.isFavourite ? Colors.redAccent : null,
                    ),
                    onPressed: onFavouriteToggle,
                    visualDensity: VisualDensity.compact,
                  ),
                  if (series.isFollowing)
                    Icon(Icons.notifications_active, size: 16, color: cs.primary),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}