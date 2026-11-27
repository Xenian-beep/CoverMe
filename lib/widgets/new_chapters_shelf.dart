import 'package:flutter/material.dart';

import '../models/series.dart';
import '../services/scraper_service.dart';
import 'cover_image.dart';

// Top of the library: a horizontal shelf of the series that have a chapter I haven't read, each cover with its newest chapter on it.
class NewChaptersShelf extends StatelessWidget {
  final List<Series> series;
  final ValueChanged<Series> onOpen;
  final ValueChanged<Series> onLongPress;
  final VoidCallback onSeeAll;

  static const double _coverWidth = 108;
  static const double _coverHeight = 152;
  static const int _maxShown = 12;

  const NewChaptersShelf({
    super.key,
    required this.series,
    required this.onOpen,
    required this.onLongPress,
    required this.onSeeAll,
  });

  String _siteName(Series s) {
    if (s.sourceSite.isEmpty) return '';
    return (ScraperService.getSiteConfig(s.sourceSite)?['displayName'] ?? '')
        .toString();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final shown = series.take(_maxShown).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 8, 0),
          child: Row(
            children: [
              Text(
                'New chapters',
                style: Theme.of(context)
                    .textTheme
                    .titleMedium
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: cs.primaryContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '${series.length}',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: cs.onPrimaryContainer,
                  ),
                ),
              ),
              const Spacer(),
              TextButton(onPressed: onSeeAll, child: const Text('See all')),
            ],
          ),
        ),
        SizedBox(
          height: 228,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
            itemCount: shown.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (context, i) {
              final s = shown[i];
              final site = _siteName(s);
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
                          Positioned(
                            left: 6,
                            bottom: 6,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: cs.primary,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                'Ch. ${s.lastKnownChapter}',
                                style: TextStyle(
                                  color: cs.onPrimary,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                ),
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
                      if (site.isNotEmpty)
                        Text(
                          site,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10,
                            color: cs.onSurfaceVariant,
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
    );
  }
}
