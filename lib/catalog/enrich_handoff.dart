import 'dart:convert';
import 'dart:io';

import '../models/scraped_manga.dart';
import '../services/scraper_service.dart';
import 'catalog_enricher.dart';
import 'catalog_entry.dart';
import 'catalog_inbox.dart';
import 'catalog_store.dart';

// Lets enrichment run while the app is closed. The background task (its own isolate, which must not open the catalogue's Hive boxes) can't see the catalogue, so the two sides trade small files next to the Hive boxes:
//
//   enrich_queue.json   written by the app when it goes to the background: the entries still waiting for details.
//   enrich_outbox.json  written by the background task: what the lookups found for them.
//
// The task looks the queued entries up (the same code the app uses), appends the findings to the outbox and removes the entries it finished from the queue. When the app opens or resumes it applies the outbox to the catalogue and deletes it.
class EnrichHandoff {
  static const String _queueName = 'enrich_queue.json';
  static const String _outboxName = 'enrich_outbox.json';

  // Most entries the app queues; the background task works through them over several runs.
  static const int _queueSize = 300;

  // Entries looked up per step in the background. The deadline is only checked between steps, so a step is kept short.
  static const int _chunk = 6;

  static Future<void> _write(File file, Object json) async {
    // Written to a temporary file and renamed, so the other side never reads half a file.
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode(json), flush: true);
    await tmp.rename(file.path);
  }

  static Future<Map?> _read(File file) async {
    try {
      if (!await file.exists()) return null;
      final j = jsonDecode(await file.readAsString());
      return j is Map ? j : null;
    } catch (_) {
      return null; // a damaged file is simply dropped
    }
  }

  // ---------- app isolate ----------

  // Leaves the entries that still need details for the background task. Called when the app goes to the background.
  static Future<void> writeQueue() async {
    final file = CatalogInbox.fileIn(_queueName);
    final store = CatalogStore.instance;
    if (file == null || !store.isReady) return;

    CatalogEnricher.settleMangaDexEntries(store);
    final now = DateTime.now().millisecondsSinceEpoch;
    final waiting = store.all
        .where((e) => CatalogEnricher.eligible(e, now))
        .toList()
      ..sort((a, b) => b.activityAt.compareTo(a.activityAt));

    try {
      if (waiting.isEmpty) {
        if (await file.exists()) await file.delete();
        return;
      }
      await _write(file, {
        'at': now,
        'entries': [for (final e in waiting.take(_queueSize)) e.toJson()],
      });
    } catch (_) {
      // The queue is a convenience; the app enriches on its own anyway.
    }
    await store.flush();
  }

  // Applies what the background task found. Returns how many entries it covered.
  static Future<int> drain() async {
    final file = CatalogInbox.fileIn(_outboxName);
    if (file == null) return 0;
    final data = await _read(file);
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
    final found = data?['findings'];
    if (found is! Map || found.isEmpty) return 0;

    final store = CatalogStore.instance;
    await store.init();

    var count = 0;
    for (final raw in found.values) {
      if (raw is! Map) continue;
      final f = EnrichFinding.fromJson(Map<String, dynamic>.from(raw));
      final e = store.get(f.id);
      if (e == null) continue; // merged into another entry since it was queued

      for (final m in f.sources) {
        store.upsertScraped(m);
      }
      for (final m in f.metas) {
        CatalogEnricher.apply(e, m);
      }
      await store.reconcile(e);
      CatalogEnricher.recordOutcome(e);
      store.touch(e);
      count++;
    }
    await store.flush();
    return count;
  }

  // ---------- background isolate ----------

  // Looks up queued entries until [deadline] passes or the queue is empty. Touches no catalogue box. Returns how many entries were looked up.
  static Future<int> runBackground({required DateTime deadline}) async {
    final queueFile = CatalogInbox.fileIn(_queueName);
    final outboxFile = CatalogInbox.fileIn(_outboxName);
    if (queueFile == null || outboxFile == null) return 0;

    final queue = await _read(queueFile);
    final raw = queue?['entries'];
    if (raw is! List || raw.isEmpty) return 0;
    if (ScraperService.supportedSites.isEmpty) await ScraperService.initRules();

    // Earlier findings the app hasn't applied yet are kept.
    final outbox = await _read(outboxFile);
    final findings = <String, dynamic>{
      if (outbox?['findings'] is Map)
        ...Map<String, dynamic>.from(outbox!['findings'] as Map),
    };

    var done = 0;
    while (done < raw.length && DateTime.now().isBefore(deadline)) {
      final slice = raw.skip(done).take(_chunk).toList();
      final work = <CatalogEntry>[];
      for (final r in slice) {
        if (r is! Map) continue;
        try {
          work.add(CatalogEntry.fromJson(Map<String, dynamic>.from(r)));
        } catch (_) {}
      }

      if (work.isNotEmpty) {
        final outcome = await CatalogEnricher.lookup(
          work,
          siteLimit: _chunk,
          searchLimit: 3,
          hooks: EnrichHooks(
            alive: (_) => true,
            changed: (_) async => 0,
            addSource: (e, m) async => _attach(e, m),
          ),
        );
        for (final f in outcome.findings.values) {
          findings[f.id] = f.toJson();
        }
      }
      done += slice.length;

      // Saved after every step, so a task that is stopped by the system loses at most one step.
      await _write(outboxFile, {
        'at': DateTime.now().millisecondsSinceEpoch,
        'findings': findings,
      });
      if (done >= raw.length) {
        if (await queueFile.exists()) await queueFile.delete();
      } else {
        await _write(queueFile, {
          'at': queue?['at'] ?? 0,
          'entries': raw.skip(done).toList(),
        });
      }
    }
    return done;
  }

  // Stand-in for the catalogue's merge: lets the lookups see a source found by title search (for the site-page step) on the queued copy of the entry.
  static void _attach(CatalogEntry e, ScrapedManga m) {
    if (e.sources.any((s) => s.url == m.sourceUrl)) return;
    e.sources.add(CatalogSource(
      site: m.sourceSite,
      url: m.sourceUrl,
      latestChapter: m.latestChapter,
      coverUrl: m.coverUrl,
      rating: m.rating,
      ratingCount: m.ratingCount,
    ));
  }
}
