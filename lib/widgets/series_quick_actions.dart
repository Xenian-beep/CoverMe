import 'package:flutter/material.dart';

import '../models/series.dart';

// Long-press menu for a library series: the things that used to need opening the detail screen first.
Future<void> showSeriesQuickActions(
  BuildContext context,
  Series series, {
  required VoidCallback onOpen,
}) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (sheetContext) {
      void close() => Navigator.pop(sheetContext);

      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  series.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(sheetContext)
                      .textTheme
                      .titleMedium
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.menu_book_outlined),
              title: const Text('Open'),
              onTap: () {
                close();
                onOpen();
              },
            ),
            if (series.hasUpdate)
              ListTile(
                leading: const Icon(Icons.done_all),
                title: Text('Mark Ch. ${series.lastKnownChapter} as read'),
                onTap: () {
                  series.lastReadChapter = series.lastKnownChapter;
                  series.lastReadAt = DateTime.now().millisecondsSinceEpoch;
                  series.save();
                  close();
                },
              ),
            ListTile(
              leading: Icon(
                series.isFavourite ? Icons.favorite : Icons.favorite_border,
                color: series.isFavourite ? Colors.redAccent : null,
              ),
              title: Text(
                series.isFavourite
                    ? 'Remove from favourites'
                    : 'Add to favourites',
              ),
              onTap: () {
                series.isFavourite = !series.isFavourite;
                series.save();
                close();
              },
            ),
            ListTile(
              leading: Icon(
                series.isFollowing
                    ? Icons.notifications_off_outlined
                    : Icons.notifications_active_outlined,
              ),
              title: Text(
                series.isFollowing
                    ? 'Stop following'
                    : 'Follow for new-chapter alerts',
              ),
              onTap: () {
                series.isFollowing = !series.isFollowing;
                series.save();
                close();
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      );
    },
  );
}