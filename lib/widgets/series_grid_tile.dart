import 'package:flutter/material.dart';

import '../models/series.dart';
import 'cover_image.dart';

// Grid-view tile: full cover with the title over a dark fade, a NEW badge and a favourite button in the corner.
class SeriesGridTile extends StatelessWidget {
  final Series series;
  final VoidCallback onFavouriteToggle;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  const SeriesGridTile({
    super.key,
    required this.series,
    required this.onFavouriteToggle,
    required this.onTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: GestureDetector(
        onTap: onTap,
        onLongPress: onLongPress,
        child: LayoutBuilder(
          builder: (context, c) => Stack(
            fit: StackFit.expand,
            children: [
              CoverImage(
                url: series.coverUrl,
                sourceSite: series.sourceSite,
                width: c.maxWidth,
                height: c.maxHeight,
                radius: 0,
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  padding: const EdgeInsets.fromLTRB(8, 28, 8, 8),
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Colors.black87],
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        series.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (series.lastKnownChapter.isNotEmpty)
                        Text(
                          'Ch. ${series.lastKnownChapter}',
                          style: const TextStyle(
                              color: Colors.white70, fontSize: 10),
                        ),
                    ],
                  ),
                ),
              ),
              if (series.hasUpdate)
                Positioned(
                  top: 6,
                  left: 6,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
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
              Positioned(
                top: 0,
                right: 0,
                child: IconButton(
                  iconSize: 20,
                  visualDensity: VisualDensity.compact,
                  style: IconButton.styleFrom(backgroundColor: Colors.black38),
                  icon: Icon(
                    series.isFavourite ? Icons.favorite : Icons.favorite_border,
                    color: series.isFavourite ? Colors.redAccent : Colors.white,
                  ),
                  onPressed: onFavouriteToggle,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}