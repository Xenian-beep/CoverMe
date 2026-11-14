import 'dart:async';

import '../services/scraper_service.dart';
import 'catalog_store.dart';
import 'site_crawler.dart';

class SyncResult {
  final int pagesFetched;
  final int itemsSeen;
  final int added;
  final List<String> failedSites;

  const SyncResult(
      this.pagesFetched, this.itemsSeen, this.added, this.failedSites);
}

// Fills the catalogue from every site that has a "browse" block in the gist.
//
// Each run does two things per site:
//   1. re-reads the first [freshPages] pages (newest updates, cheap), so new
//      chapters and new series show up quickly;
//   2. continues a "deep" crawl from where the last run stopped, reading up
//      to [deepPages] more pages, so the catalogue grows over time.
class CatalogSync {
  CatalogSync._();
  static final CatalogSync instance = CatalogSync._();

  static const Duration _delay = Duration(milliseconds: 700);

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
      return cfg != null &&
          (cfg['type'] == 'mangadex' ||
              (cfg['browse'] is Map && cfg['listing'] is Map));
    }).toList();

    var pages = 0, seen = 0;
    final before = store.length;
    final failed = <String>[];

    try {
      // Sites run side by side; pages within one site run one at a time.
      await Future.wait(sites.map((site) async {
        final r = await _syncSite(
          site,
          freshPages,
          deepPages,
          onProgress,
        );
        pages += r.$1;
        seen += r.$2;
        if (r.$1 == 0) failed.add(site);
      }));
    } finally {
      await store.flush();
      _running = false;
    }

    return SyncResult(pages, seen, store.length - before, failed);
  }

  // Returns (pagesFetched, itemsSeen).
  Future<(int, int)> _syncSite(
    String site,
    int freshPages,
    int deepPages,
    void Function(String)? onProgress,
  ) async {
    final store = CatalogStore.instance;
    var pages = 0, seen = 0;
    var totalPages = int.tryParse(store.meta('total:$site') ?? '') ?? 0;

    // 1 = read ok, 0 = request failed (retry next run), -1 = past the end
    Future<int> readPage(int page) async {
      onProgress?.call('$site: page $page');
      final result = await SiteCrawler.fetch(site, page);
      if (result == null) return 0;
      if (result.items.isEmpty) return -1;

      for (var i = 0; i < result.items.length; i++) {
        store.upsertScraped(
          result.items[i],
          recencyRank: (page - 1) * 1000 + i,
        );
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

    // 1. newest pages
    for (var p = 1; p <= freshPages; p++) {
      if (await readPage(p) != 1) break;
    }

    // 2. deep crawl, resuming where the last run stopped
    var cursor = int.tryParse(store.meta('cursor:$site') ?? '') ?? 0;
    if (cursor <= freshPages) cursor = freshPages + 1;

    for (var n = 0; n < deepPages; n++) {
      if (totalPages > 0 && cursor > totalPages) {
        cursor = freshPages + 1; // reached the end: start over next time
        break;
      }
      final r = await readPage(cursor);
      if (r == 0) break; // transient failure: try this page again next run
      if (r == -1) {
        cursor = freshPages + 1; // past the last page: start over next time
        break;
      }
      cursor++;
    }
    await store.setMeta('cursor:$site', '$cursor');

    return (pages, seen);
  }
}