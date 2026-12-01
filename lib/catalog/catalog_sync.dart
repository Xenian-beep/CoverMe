import 'dart:async';

import '../services/scraper_service.dart';
import 'catalog_store.dart';
import 'site_crawler.dart';
import 'time_probe.dart';
import '../models/scraped_manga.dart';

class SyncResult {
  final int pagesFetched;
  final int itemsSeen;
  final int added;
  final List<String> failedSites;

  const SyncResult(
      this.pagesFetched, this.itemsSeen, this.added, this.failedSites);
}

// Fills the catalogue from every site that has a "browse" block in the gist, using each site's latest-updates listing. Each run does two things per site: it re-reads the newest pages (these define the site's current "latest" order, every series on them gets its position, and series that fell out of them are moved down), then it continues a deeper crawl from where the last run stopped, numbering positions the same way.
class CatalogSync {
  CatalogSync._();
  static final CatalogSync instance = CatalogSync._();

  static const Duration _delay = Duration(milliseconds: 700);

  // Series pages opened per site and round to read a release time the listing doesn't give.
  static const int _probesPerRun = 10;

  bool _running = false;
  bool get running => _running;

  Future<SyncResult> run({
    int freshPages = 2,
    int deepPages = 5,
    void Function(String message)? onProgress,
  }) async {
    if (_running) return const SyncResult(0, 0, 0, []);
    _running = true;

    final store = CatalogStore.instance;
    await store.init();

    final sites = ScraperService.supportedSites.where((s) {
      final cfg = ScraperService.getSiteConfig(s);
      return cfg != null && (cfg['type'] == 'mangadex' || cfg['browse'] is Map);
    }).toList();

    var pages = 0, seen = 0;
    final before = store.length;
    final failed = <String>[];

    try {
      // Sites run side by side; pages within one site run one at a time.
      await Future.wait(sites.map((site) async {
        final r = await _syncSite(site, freshPages, deepPages, onProgress);
        pages += r.$1;
        seen += r.$2;
        if (r.$1 == 0) failed.add(site);
      }));
    } finally {
      await store.flush();
      store.publishTopUpdates();
      _running = false;
    }

    return SyncResult(pages, seen, store.length - before, failed);
  }

  // Sites that don't put a release time in their listing: reads the newest chapter's time from the series page, a few per site, for series near the top of their list. Run in the background, never on the way to showing page 1. A page that gives nothing is marked (-1) so it isn't asked again until the series moves up its list.
  Future<void> probeTimes() async {
    final store = CatalogStore.instance;
    for (final site in ScraperService.supportedSites) {
      if (!TimeProbe.canProbe(site)) continue;
      for (final (entry, src) in store.needingTime(site, limit: _probesPerRun)) {
        final t = await TimeProbe.read(src);
        src.latestAt = t > 0 ? t : -1;
        store.touch(entry);
        await Future.delayed(_delay);
      }
    }
    await store.flush();
  }

  // Applies a newest block that was fetched earlier (by the background task, through the inbox file) exactly as reading the site's newest pages live would.
  Future<void> applyLatest(String site, List<ScrapedManga> items) async {
    final cfg = ScraperService.getSiteConfig(site);
    if (cfg == null || items.isEmpty) return;
    final store = CatalogStore.instance;

    final browse = cfg['browse'];
    final ranked = !(browse is Map && browse['latestOrdered'] == false);

    final top = <String>{};
    for (var i = 0; i < items.length; i++) {
      final e = store.upsertScraped(
        items[i],
        recencyRank: i,
        rank: ranked ? i : null,
      );
      top.add(e.id);
    }
    if (ranked) store.demoteUnseen(site, top, items.length);
    await store.flush();
  }

  // Returns (pagesFetched, itemsSeen).
  Future<(int, int)> _syncSite(
    String site,
    int freshPages,
    int deepPages,
    void Function(String)? onProgress,
  ) async {
    final store = CatalogStore.instance;
    final cfg = ScraperService.getSiteConfig(site);
    final browse = cfg?['browse'];

    // A site whose listing isn't in latest-first order must not rank its series, or its arbitrary order would land at the top of Discover.
    final ranked = !(browse is Map && browse['latestOrdered'] == false);

    // MangaDex pages hold 100 series, so one page is plenty for the newest block.
    final topPages = cfg?['type'] == 'mangadex' ? 1 : 2;
    final fresh = freshPages > topPages ? topPages : freshPages;

    var pages = 0, seen = 0;
    var totalPages = int.tryParse(store.meta('total:$site') ?? '') ?? 0;

    // 1 = read ok, 0 = request failed (retry next run), -1 = past the end
    Future<int> readPage(int page, int firstPosition, Set<String>? ids) async {
      onProgress?.call('$site: page $page');
      final result = await SiteCrawler.fetch(site, page);
      if (result == null) return 0;
      if (result.items.isEmpty) return -1;

      if (page == 1) {
        await store.setMeta('pagesize:$site', '${result.items.length}');
      }
      for (var i = 0; i < result.items.length; i++) {
        final position = firstPosition + i;
        final e = store.upsertScraped(
          result.items[i],
          recencyRank: position,
          rank: ranked ? position : null,
        );
        ids?.add(e.id);
      }
      pages++;
      seen += result.items.length;
      if (result.totalPages > 0) {
        totalPages = result.totalPages;
        await store.setMeta('total:$site', '$totalPages');
      }
      await store.flush();
      await Future.delayed(_delay);
      return 1;
    }

    // 1. the newest pages: they are the site's current latest order
    final top = <String>{};
    var topItems = 0;
    for (var p = 1; p <= fresh; p++) {
      if (await readPage(p, seen, top) != 1) break;
      topItems = seen;
    }
    if (ranked && topItems > 0) store.demoteUnseen(site, top, topItems);

    // 2. deeper crawl, resuming where the last run stopped
    var cursor = int.tryParse(store.meta('cursor:$site') ?? '') ?? 0;
    if (cursor <= topPages) cursor = topPages + 1;
    final pageSize = int.tryParse(store.meta('pagesize:$site') ?? '') ?? 20;

    for (var n = 0; n < deepPages; n++) {
      if (totalPages > 0 && cursor > totalPages) {
        cursor = topPages + 1; // reached the end: start over next time
        break;
      }
      final r = await readPage(cursor, (cursor - 1) * pageSize, null);
      if (r == 0) break; // transient failure: try this page again next run
      if (r == -1) {
        cursor = topPages + 1; // past the last page: start over next time
        break;
      }
      cursor++;
    }
    await store.setMeta('cursor:$site', '$cursor');

    return (pages, seen);
  }
}