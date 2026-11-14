import '../services/series_matcher.dart';
import 'catalog_entry.dart';
import 'catalog_store.dart';
import 'meta_providers.dart';
import 'taxonomy.dart';

class EnrichResult {
  final int processed;
  final int viaMangaDex;
  final int viaAniList;
  final int viaSitePage;
  final int merged;
  final int unmatched;

  const EnrichResult({
    this.processed = 0,
    this.viaMangaDex = 0,
    this.viaAniList = 0,
    this.viaSitePage = 0,
    this.merged = 0,
    this.unmatched = 0,
  });
}

class CatalogEnricher {
  CatalogEnricher._();
  static final CatalogEnricher instance = CatalogEnricher._();

  static const int _retryAfterMs = 3 * 24 * 60 * 60 * 1000;
  static const int _maxTries = 3;

  bool _running = false;
  bool get running => _running;

  static int _rank(String? provider) {
    if (provider == null || provider.isEmpty) return 0;
    if (provider == 'user') return 100;
    if (provider.startsWith('mangadex')) return 80;
    if (provider == 'anilist') return 70;
    if (provider.startsWith('site:')) return 10;
    return 5; // raw value copied from a listing page
  }

  static bool _eligible(CatalogEntry e, int now) {
    if (e.enrichState == CatalogEntry.pending) return true;
    if (e.enrichState == CatalogEntry.done) return false;
    return e.enrichTries < _maxTries && now - e.enrichedAt > _retryAfterMs;
  }

  // [priorityIds] are looked at first (e.g. the entries on the Discover page the user is viewing), then the most recently active entries.
  Future<EnrichResult> run({
    int limit = 40,
    int siteLimit = 15,
    List<String> priorityIds = const [],
    void Function(String message)? onProgress,
  }) async {
    if (_running) return const EnrichResult();
    _running = true;

    final store = CatalogStore.instance;
    await store.init();

    var viaMd = 0, viaAl = 0, viaSite = 0, merged = 0, unmatched = 0;
    final touched = <String>[];

    try {
      final now = DateTime.now().millisecondsSinceEpoch;

      // Entries that arrived from MangaDex are already complete: no requests.
      for (final e in store.all.toList()) {
        if (e.enrichState == CatalogEntry.pending &&
            e.mangadexId.isNotEmpty &&
            e.genres.isNotEmpty &&
            e.status.isNotEmpty) {
          e.enrichState = CatalogEntry.done;
          e.enrichedAt = now;
          store.touch(e);
        }
      }

      // Picks who to work on.
      final candidates = <CatalogEntry>[];
      final chosen = <String>{};
      for (final id in priorityIds) {
        final e = store.get(id);
        if (e != null && _eligible(e, now) && chosen.add(e.id)) {
          candidates.add(e);
        }
      }
      final rest = store.all
          .where((e) => !chosen.contains(e.id) && _eligible(e, now))
          .toList()
        ..sort((a, b) => b.activityAt.compareTo(a.activityAt));
      candidates.addAll(rest);
      final work = candidates.take(limit).toList();

      bool alive(CatalogEntry e) => store.get(e.id) != null;

      // 1. MangaDex
      var n = 0;
      for (final e in work) {
        if (!alive(e) || e.mangadexId.isNotEmpty) continue;
        onProgress?.call('MangaDex ${++n}/${work.length}: ${e.title}');
        final m = await MangaDexMeta.lookup(e);
        if (m != null) {
          _apply(e, m);
          viaMd++;
          merged += await store.reconcile(e);
        }
      }

      // 2. AniList, only for entries still missing something
      final needAniList = work
          .where((e) =>
              alive(e) &&
              e.anilistId == 0 &&
              (e.genres.isEmpty || e.status.isEmpty || e.type.isEmpty))
          .toList();
      if (needAniList.isNotEmpty) {
        onProgress?.call('AniList: ${needAniList.length} titles');
        final found = await AniListMeta.lookupBatch(needAniList);
        for (final e in needAniList) {
          final m = found[e.id];
          if (m == null || !alive(e)) continue;
          _apply(e, m);
          viaAl++;
          merged += await store.reconcile(e);
        }
      }

      // 3. The sites' own series pages
      var siteCount = 0;
      for (final e in work) {
        if (siteCount >= siteLimit) break;
        if (!alive(e) || !(e.genres.isEmpty || e.status.isEmpty)) continue;
        if (!SitePageMeta.canRead(e)) continue;

        siteCount++;
        onProgress?.call('Site page $siteCount/$siteLimit: ${e.title}');
        final results = await SitePageMeta.fetch(e);
        if (results.isEmpty) continue;
        for (final m in results) {
          _apply(e, m);
        }
        viaSite++;
        merged += await store.reconcile(e);
      }

      // Record how each one ended up.
      for (final e in work) {
        if (!alive(e)) continue;
        if (e.genres.isNotEmpty && e.status.isNotEmpty) {
          e.enrichState = CatalogEntry.done;
        } else if (e.genres.isNotEmpty ||
            e.status.isNotEmpty ||
            e.type.isNotEmpty) {
          e.enrichState = CatalogEntry.partial;
        } else {
          e.enrichState = CatalogEntry.unmatched;
          unmatched++;
        }
        e.enrichTries++;
        e.enrichedAt = DateTime.now().millisecondsSinceEpoch;
        store.touch(e);
        touched.add(e.id);
      }
    } finally {
      await store.flush();
      _running = false;
    }

    return EnrichResult(
      processed: touched.length,
      viaMangaDex: viaMd,
      viaAniList: viaAl,
      viaSitePage: viaSite,
      merged: merged,
      unmatched: unmatched,
    );
  }

  static void _apply(CatalogEntry e, MetaResult m) {
    final c = Taxonomy.classify(m.labels);

    e.genres.addAll(c.genres);
    e.tags.addAll(c.tags);
    if (c.genres.isNotEmpty) {
      e.provenance.putIfAbsent('genres', () => m.provider);
    }

    _setRanked(e, 'type', m.type.isNotEmpty ? m.type : c.type, m.provider);
    _setRanked(e, 'status', m.status, m.provider);

    final known = SeriesMatcher.normalizedTitles(e.allTitles).toSet();
    for (final a in m.altTitles) {
      final norm = SeriesMatcher.normalizeTitle(a);
      if (norm.length >= 3 && known.add(norm)) e.altTitles.add(a.trim());
    }

    e.description =
        CatalogStore.betterDescription(e.description, m.description);
    if (m.mangadexId.isNotEmpty) e.mangadexId = m.mangadexId;
    if (m.anilistId != 0) e.anilistId = m.anilistId;
  }

  // Sets 'type' or 'status' unless a stronger source already supplied it.
  static void _setRanked(
    CatalogEntry e,
    String field,
    String value,
    String provider,
  ) {
    if (value.isEmpty) return;
    final current = field == 'type' ? e.type : e.status;
    if (current.isNotEmpty &&
        _rank(e.provenance[field]) >= _rank(provider)) {
      return;
    }
    if (field == 'type') {
      e.type = value;
    } else {
      e.status = value;
    }
    e.provenance[field] = provider;
  }
}