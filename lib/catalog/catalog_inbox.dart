import 'dart:convert';
import 'dart:io';

import 'package:hive/hive.dart';

import '../models/scraped_manga.dart';
import '../services/scraper_service.dart';
import 'catalog_store.dart';
import 'catalog_sync.dart';
import 'site_crawler.dart';

// Lets the background task (its own isolate, which must not touch the catalogue's Hive boxes) hand the newest releases to the app: it fetches the newest pages of every site and leaves them in one small file next to the Hive boxes; when the app opens or resumes it reads the file and merges it into the catalogue, then deletes it.
class CatalogInbox {
  static const String _fileName = 'catalog_inbox.json';

  // The file lives in the same folder as the Hive boxes, which both isolates can find.
  static File? fileIn(String name) {
    if (!Hive.isBoxOpen('configBox')) return null;
    final path = Hive.box('configBox').path;
    if (path == null) return null;
    return File('${File(path).parent.path}/$name');
  }

  static File? _file() => fileIn(_fileName);

  // Background isolate: fetch and write. Touches no catalogue box.
  static Future<void> collect() async {
    final file = _file();
    if (file == null) return;
    if (ScraperService.supportedSites.isEmpty) await ScraperService.initRules();

    final sites = ScraperService.supportedSites.where((s) {
      final cfg = ScraperService.getSiteConfig(s);
      return cfg != null && (cfg['type'] == 'mangadex' || cfg['browse'] is Map);
    });

    final bySite = <String, List<Map<String, dynamic>>>{};
    await Future.wait(sites.map((site) async {
      final cfg = ScraperService.getSiteConfig(site);
      final pages = cfg?['type'] == 'mangadex' ? 1 : 2;

      final items = <ScrapedManga>[];
      for (var p = 1; p <= pages; p++) {
        final r = await SiteCrawler.fetch(site, p);
        if (r == null || r.items.isEmpty) break;
        items.addAll(r.items);
        await Future.delayed(const Duration(milliseconds: 700));
      }
      if (items.isNotEmpty) bySite[site] = [for (final m in items) toMap(m)];
    }));
    if (bySite.isEmpty) return;

    // Written to a temporary file and renamed, so the app never reads half a file.
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(
      jsonEncode({'at': DateTime.now().millisecondsSinceEpoch, 'sites': bySite}),
      flush: true,
    );
    await tmp.rename(file.path);
  }

  // App isolate: merge what the background task left. Returns how many series it carried.
  static Future<int> drain() async {
    final file = _file();
    if (file == null || !await file.exists()) return 0;

    Map? data;
    try {
      final j = jsonDecode(await file.readAsString());
      if (j is Map) data = j;
    } catch (_) {
      // a damaged file is simply dropped
    }
    try {
      await file.delete();
    } catch (_) {}
    final sites = data?['sites'];
    if (sites is! Map) return 0;

    final store = CatalogStore.instance;
    await store.init();

    var count = 0;
    for (final entry in sites.entries) {
      final list = entry.value;
      if (list is! List) continue;
      final items = <ScrapedManga>[
        for (final m in list)
          if (m is Map) fromMap(Map<String, dynamic>.from(m)),
      ];
      await CatalogSync.instance.applyLatest(entry.key.toString(), items);
      count += items.length;
    }
    store.publishTopUpdates();
    return count;
  }

  static Map<String, dynamic> toMap(ScrapedManga m) => {
        't': m.title,
        'cv': m.coverUrl,
        'u': m.sourceUrl,
        'cu': m.chapterUrl,
        'lc': m.latestChapter,
        'd': m.description,
        's': m.sourceSite,
        'sn': m.sourceDisplayName,
        'al': m.altTitles,
        'g': m.genres,
        'st': m.status,
        'ty': m.type,
        'rf': m.referer,
        'r': m.rating,
        'rc': m.ratingCount,
        'la': m.latestAt,
      };

  static ScrapedManga fromMap(Map<String, dynamic> j) {
    List<String> strings(dynamic v) =>
        v is List ? v.map((e) => e.toString()).toList() : <String>[];
    String str(String k) => (j[k] ?? '').toString();

    return ScrapedManga(
      title: str('t'),
      coverUrl: str('cv'),
      sourceUrl: str('u'),
      chapterUrl: str('cu'),
      latestChapter: str('lc'),
      description: str('d'),
      sourceSite: str('s'),
      sourceDisplayName: str('sn'),
      altTitles: strings(j['al']),
      genres: strings(j['g']),
      status: str('st'),
      type: str('ty'),
      referer: str('rf'),
      rating: (j['r'] as num?)?.toDouble() ?? 0,
      ratingCount: (j['rc'] as num?)?.toInt() ?? 0,
      latestAt: (j['la'] as num?)?.toInt() ?? 0,
    );
  }
}