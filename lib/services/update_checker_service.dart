import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';
import '../models/series.dart';
import 'notification_service.dart';
import 'scraper_service.dart';
import 'services_repository.dart';

// Turns "Chapter 5: Making Bread", "chapter-3-2" or "17" into "5", "3.2" and "17" so values from different sources compare equal.
String normalizeChapter(String raw) {
  var s = raw.toLowerCase().trim();
  s = s.split(':').first;
  s = s.replaceFirst(RegExp(r'^chapter\s*'), '');
  s = s.replaceAll('-', '.');
  s = s.replaceFirst(RegExp(r'\.0+$'), ''); // "42.00" is chapter 42
  return s.trim();
}

class UpdateCheckerService {
  // Bumped after every refresh so screens can rebuild.
  static final ValueNotifier<int> libraryChanged = ValueNotifier(0);
  static final ValueNotifier<bool> isRefreshing = ValueNotifier(false);

  static bool _running = false;
  static DateTime? _lastRun;

  // Foreground check (app open / resume / pull-to-refresh). Updates lastKnownChapter for every series that has an auto-update source.
  static Future<int> refreshAll({bool force = false}) async {
    if (_running) return 0;
    if (!force &&
        _lastRun != null &&
        DateTime.now().difference(_lastRun!) < const Duration(minutes: 10)) {
      return 0;
    }

    _running = true;
    isRefreshing.value = true;
    var updated = 0;

    try {
      final targets = SeriesRepository()
          .getAll()
          .where((s) => s.sourceSite.isNotEmpty)
          .toList();

      // 4 at a time so I don't hammer the site and potentially get botted. :)
      for (var i = 0; i < targets.length; i += 4) {
        final chunk = targets.skip(i).take(4);
        final results = await Future.wait(chunk.map(_refreshOne));
        updated += results.where((r) => r).length;
      }
      _lastRun = DateTime.now();
    } finally {
      _running = false;
      isRefreshing.value = false;
    }

    libraryChanged.value++;
    return updated;
  }

  // Returns true if a genuinely newer chapter was found.
  static Future<bool> _refreshOne(Series s) async {
    try {
      final raw = await ScraperService.fetchLatestChapter(
        url: s.sourceUrl,
        sourceSite: s.sourceSite,
      );
      if (raw == null) return false;

      final latest = normalizeChapter(raw);
      if (latest.isEmpty) return false;

      final oldKnown = normalizeChapter(s.lastKnownChapter);
      final oldRead = normalizeChapter(s.lastReadChapter);

      var changed = false;
      if (s.lastKnownChapter != latest) {
        s.lastKnownChapter = latest;
        changed = true;
      }
      // Keeps the "read" marker in the same format so hasUpdate compares like with like.
      if (s.lastReadChapter.isNotEmpty && s.lastReadChapter != oldRead) {
        s.lastReadChapter = oldRead;
        changed = true;
      }
      if (changed) await s.save();

      return oldKnown.isNotEmpty && oldKnown != latest;
    } catch (_) {
      return false;
    }
  }

  // Background check: notifies for followed/favourite series only.
  static Future<void> backgroundCheck(
    List<Series> all,
    Box notifBox,
  ) async {
    final targets = all
        .where((s) => (s.isFollowing || s.isFavourite) && s.sourceSite.isNotEmpty)
        .toList();

    for (final s in targets) {
      final raw = await ScraperService.fetchLatestChapter(
        url: s.sourceUrl,
        sourceSite: s.sourceSite,
      );
      if (raw == null) continue;

      final latest = normalizeChapter(raw);
      final known = normalizeChapter(s.lastKnownChapter);
      if (latest.isEmpty || known.isEmpty) continue;

      final lastNotified = notifBox.get(s.sourceUrl) as String?;
      if (latest != known && latest != lastNotified) {
        try {
          await NotificationService.showNewChapter(
            id: s.sourceUrl.hashCode & 0x7fffffff,
            title: s.title,
            chapter: latest,
          );
          // Only recorded once shown, so a failure is tried again next hour.
          await notifBox.put(s.sourceUrl, latest);
        } catch (_) {}
      }
    }
  }
}