import 'dart:convert';
import 'dart:io';

import '../services/scraper_service.dart';
import 'catalog_enricher.dart';
import 'catalog_entry.dart';
import 'catalog_inbox.dart';
import 'catalog_store.dart';

// Lets the background task fill in genres / status / type without opening the catalogue (its Hive boxes must only be written by the app).
//
// It works through two small files next to the Hive boxes:
//   enrich_queue.json    app -> background: the series that still need details
//   enrich_results.json  background -> app: what the lookups found for them
//
// The app writes the queue when it goes to the background. The background task reads it, runs the same lookups the app runs (see CatalogEnricher.lookup), and leaves the findings in the results file. The app applies them when it opens or comes back to the foreground. Both files are written to a temporary file and renamed, so nobody ever reads half a file.
class EnrichHandoff {
  static const String _queueName = 'enrich_queue.json';
  static const String _resultsName = 'enrich_results.json';

  static const int _queueLimit = 40; // series handed over per queue
  static const int _chunk = 8; // series looked up between deadline checks
  static const int _maxWaiting = 300; // findings kept while the app is closed

  // ---------------------------------------------------------------- app side

  // App isolate: leaves the series the background task should look up. [priorityIds] (the ones on screen) go first, then the most recently active. Series whose findings are still waiting to be applied are not asked for again. Returns how many were queued.
  static Future<int> writeQueue({
    int limit = _queueLimit,
    List<String> priorityIds = const [],
  }) async {
    final file = CatalogInbox.fileIn(_queueName);
    if (file == null) return 0;

    final store = CatalogStore.instance;
    await store.init();
    CatalogEnricher.settleMangaDexEntries(store);

    final waiting = await _waitingIds();
    final now = DateTime.now().millisecondsSinceEpoch;

    final work = <CatalogEntry>[];
    final seen = <String>{};
    void take(CatalogEntry? e) {
      if (e == null || work.length >= limit) return;
      if (waiting.contains(e.id) || !seen.add(e.id)) return;
      if (!CatalogEnricher.eligible(e, now)) return;
      work.add(e);
    }

    for (final id in priorityIds) {
      take(store.get(id));
    }
    final rest = store.all
        .where((e) => CatalogEnricher.eligible(e, now))
        .toList()
      ..sort((a, b) => b.activityAt.compareTo(a.activityAt));
    for (final e in rest) {
      take(e);
    }

    if (work.isEmpty) {
      await _delete(file);
      return 0;
    }
    await _writeJson(file, {
      'at': now,
      'entries': [for (final e in work) e.toJson()],
    });
    return work.length;
  }

  // App isolate: applies whatever the background task found. Returns how many series it touched.
  static Future<int> apply() async {
    final file = CatalogInbox.fileIn(_resultsName);
    if (file == null || !await file.exists()) return 0;

    final findings = await _readFindings(file);
    await _delete(file);
    if (findings.isEmpty) return 0;

    final store = CatalogStore.instance;
    await store.init();

    var applied = 0;
    for (final f in findings) {
      final e = store.get(f.id);
      if (e == null) continue; // removed or merged into another series since

      for (final m in f.metas) {
        CatalogEnricher.apply(e, m);
      }
      for (final s in f.sources) {
        store.upsertScraped(s);
      }
      await store.reconcile(e);

      // The series may have been folded into a duplicate by the lines above.
      final now = store.get(f.id);
      if (now == null) {
        applied++;
        continue;
      }
      CatalogEnricher.recordOutcome(now);
      store.touch(now);
      applied++;
    }
    await store.flush();
    return applied;
  }

  // -------------------------------------------------------- background side

  // Background isolate: touches no catalogue box. Nothing new is started once [deadline] has passed; series not reached stay in the queue for the next run.
  static Future<void> runBackground({required DateTime deadline}) async {
    final queueFile = CatalogInbox.fileIn(_queueName);
    final resultsFile = CatalogInbox.fileIn(_resultsName);
    if (queueFile == null || resultsFile == null) return;
    if (!await queueFile.exists()) return;
    if (ScraperService.supportedSites.isEmpty) await ScraperService.initRules();

    final entries = <CatalogEntry>[];
    try {
      final j = jsonDecode(await queueFile.readAsString());
      final list = j is Map ? j['entries'] : null;
      if (list is List) {
        for (final m in list) {
          if (m is Map) {
            entries.add(CatalogEntry.fromJson(Map<String, dynamic>.from(m)));
          }
        }
      }
    } catch (_) {
      // a damaged queue is dropped; the app writes a new one
    }
    if (entries.isEmpty) {
      await _delete(queueFile);
      return;
    }

    // Stand-ins for the catalogue: a source found by title search is put on the working copy, so the site-page step can read it. The app adds it to the real series when it applies the findings.
    final hooks = EnrichHooks(
      alive: (_) => true,
      changed: (_) async => 0,
      addSource: (e, m) async {
        if (e.sources.any((s) => s.url == m.sourceUrl)) return;
        e.sources.add(CatalogSource(
          site: m.sourceSite,
          url: m.sourceUrl,
          latestChapter: m.latestChapter,
          coverUrl: m.coverUrl,
          rating: m.rating,
          ratingCount: m.ratingCount,
        ));
      },
    );

    final findings = <String, EnrichFinding>{};
    var done = 0;
    while (done < entries.length && DateTime.now().isBefore(deadline)) {
      final end = done + _chunk > entries.length ? entries.length : done + _chunk;
      final out = await CatalogEnricher.lookup(
        entries.sublist(done, end),
        hooks: hooks,
        siteLimit: 3,
        searchLimit: 2,
      );
      findings.addAll(out.findings);
      done = end;
    }
    if (findings.isEmpty) return; // out of time before the first chunk; try again next run

    // Findings the app hasn't applied yet are kept; newer ones replace older ones for the same series.
    final merged = <String, Map<String, dynamic>>{};
    for (final f in await _readFindings(resultsFile)) {
      merged[f.id] = f.toJson();
    }
    for (final f in findings.values) {
      merged.remove(f.id);
      merged[f.id] = f.toJson();
    }
    final keep = merged.values.toList();
    final trimmed = keep.length > _maxWaiting
        ? keep.sublist(keep.length - _maxWaiting)
        : keep;
    await _writeJson(resultsFile, {
      'at': DateTime.now().millisecondsSinceEpoch,
      'findings': trimmed,
    });

    // What wasn't reached stays queued.
    final left = entries.sublist(done);
    if (left.isEmpty) {
      await _delete(queueFile);
    } else {
      await _writeJson(queueFile, {
        'at': DateTime.now().millisecondsSinceEpoch,
        'entries': [for (final e in left) e.toJson()],
      });
    }
  }

  // ----------------------------------------------------------------- helpers

  static Future<List<EnrichFinding>> _readFindings(File file) async {
    final out = <EnrichFinding>[];
    try {
      if (!await file.exists()) return out;
      final j = jsonDecode(await file.readAsString());
      final list = j is Map ? j['findings'] : null;
      if (list is List) {
        for (final m in list) {
          if (m is Map) {
            out.add(EnrichFinding.fromJson(Map<String, dynamic>.from(m)));
          }
        }
      }
    } catch (_) {
      // a damaged file is treated as empty
    }
    return out;
  }

  static Future<Set<String>> _waitingIds() async {
    final file = CatalogInbox.fileIn(_resultsName);
    if (file == null) return <String>{};
    return {for (final f in await _readFindings(file)) f.id};
  }

  static Future<void> _writeJson(File file, Object data) async {
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode(data), flush: true);
    await tmp.rename(file.path);
  }

  static Future<void> _delete(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }
}