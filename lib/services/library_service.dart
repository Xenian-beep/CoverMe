import '../models/scraped_manga.dart';
import '../models/series.dart';
import 'scraper_service.dart';
import 'series_matcher.dart';
import 'services_repository.dart';
import 'update_checker_service.dart' show normalizeChapter;

class AddResult {
  final Series series;
  final bool linked; // true = matched an existing series and linked this source
  const AddResult(this.series, this.linked);
}

class LibraryService {
  static String categoryFor(String type) {
    switch (type) {
      case 'manhwa':
        return 'Manhwa';
      case 'manhua':
        return 'Manhua';
      default:
        return 'Manga';
    }
  }

  static Future<AddResult> addEntry(DiscoverEntry e) async {
    final repo = SeriesRepository();

    // Already have this series (maybe from another source)? Link it instead.
    final existing = await SeriesMatcher.findInLibrary(e.sources, repo.getAll());
    if (existing != null) {
      for (final s in e.sources) {
        existing.addMirror(s.sourceSite, s.sourceUrl);
      }
      final names = <String>{...existing.altTitleList, ...e.allTitles}
        ..remove(existing.title);
      existing.altTitles = names.join('\n');
      if (existing.description.isEmpty) existing.description = e.description;
      await existing.save();
      return AddResult(existing, true);
    }

    final p = e.primary;
    var raw = p.latestChapter;
    if (raw.isEmpty) {
      raw = await ScraperService.fetchLatestChapter(
            url: p.sourceUrl,
            sourceSite: p.sourceSite,
          ) ??
          '';
    }

    final series = Series(
      title: e.title,
      coverUrl: e.coverSource.coverUrl,
      sourceUrl: p.sourceUrl,
      category: categoryFor(e.type),
      lastKnownChapter: normalizeChapter(raw),
      sourceSite: p.sourceSite,
      altTitles: e.allTitles.where((t) => t != e.title).join('\n'),
      description: e.description,
    );
    for (final s in e.sources.skip(1)) {
      series.addMirror(s.sourceSite, s.sourceUrl);
    }

    await repo.addSeries(series);
    return AddResult(series, false);
  }
}