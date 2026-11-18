import '../models/scraped_manga.dart';
import '../services/scraper_service.dart';
import 'catalog_entry.dart';
import 'catalog_store.dart';
import 'meta_providers.dart';
import 'site_crawler.dart';

// Looks for new places to read a series that is already in the catalogue. Only sites that don't carry it yet are searched, and the sources it already has are never removed.
class SourceFinder {
  static const Duration _gap = Duration(milliseconds: 800);

  // Searches every site that doesn't have the series yet and returns how many sources were added. The check date is always updated, so a series with nothing new waits a bit longer before the next check.
  static Future<int> check(CatalogEntry e) async {
    final store = CatalogStore.instance;
    final before = e.sources.length;
    final have = e.sources.map((s) => s.site).toSet();

    for (final site in ScraperService.supportedSites) {
      if (have.contains(site)) continue;

      final found = await _search(site, e);
      if (found != null) store.upsertScraped(found);
    }

    // The new source may have landed on a duplicate entry: fold it back in.
    await store.reconcile(e);

    final added = e.sources.length - before;
    e.sourcesCheckedAt = DateTime.now().millisecondsSinceEpoch;
    e.sourceMisses = added > 0 ? 0 : e.sourceMisses + 1;
    store.touch(e);
    return added;
  }

  static Future<ScrapedManga?> _search(String site, CatalogEntry e) async {
    final cfg = ScraperService.getSiteConfig(site);
    if (cfg == null) return null;

    if (cfg['type'] == 'mangadex') return MangaDexMeta.findSource(site, e);

    // Sites without a searchUrlTemplate in the gist are skipped here; the background crawl still finds them eventually.
    final browse = cfg['browse'];
    final template =
        browse is Map ? (browse['searchUrlTemplate'] ?? '').toString() : '';
    if (template.isEmpty) return null;

    final queries = <String>{
      e.title.trim(),
      ...e.altTitles.where((t) => t.trim().length >= 3).take(1).map((t) => t.trim()),
    }..removeWhere((q) => q.isEmpty);

    for (final q in queries) {
      final page = await SiteCrawler.fetch(
        site,
        1,
        template: template,
        vars: {'query': q},
      );
      await Future.delayed(_gap);
      if (page == null) continue;

      for (final item in page.items) {
        if (sameSeries(e.allTitles, [item.title, ...item.altTitles])) {
          return item;
        }
      }
    }
    return null;
  }
}