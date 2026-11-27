import '../models/scraped_manga.dart';
import '../services/series_matcher.dart';
import 'catalog_entry.dart';
import 'catalog_inbox.dart';
import 'catalog_store.dart';
import 'meta_providers.dart';
import 'source_finder.dart';
import 'taxonomy.dart';

class EnrichResult {
  final int processed;
  final int viaMangaDex;
  final int viaAniList;
  final int viaSitePage;
  final int viaTitleSearch;
  final int merged;
  final int unmatched;

  const EnrichResult({
    this.processed = 0,
    this.viaMangaDex = 0,
    this.viaAniList = 0,
    this.viaSitePage = 0,
    this.viaTitleSearch = 0,
    this.merged = 0,
    this.unmatched = 0,
  });
}

// Everything the lookups learned about one entry, kept apart from the catalogue so it can be applied later, or written to a file by the background task and applied by the app. An entry that was looked at but gave nothing still has a finding (with empty lists).
class EnrichFinding {
  final String id;
  final List<MetaResult> metas = [];
  final List<ScrapedManga> sources = [];

  EnrichFinding(this.id);

  Map<String, dynamic> toJson() => {
        'id': id,
        'm': [for (final m in metas) m.toJson()],
        's': [for (final s in sources) CatalogInbox.toMap(s)],
      };

  factory EnrichFinding.fromJson(Map<String, dynamic> j) {
    final f = EnrichFinding((j['id'] ?? '').toString());
    for (final m in (j['m'] as List? ?? const [])) {
      if (m is Map) f.metas.add(MetaResult.fromJson(Map<String, dynamic>.from(m)));
    }
    for (final s in (j['s'] as List? ?? const [])) {
      if (s is Map) f.sources.add(CatalogInbox.fromMap(Map<String, dynamic>.from(s)));
    }
    return f;
  }
}

// What [CatalogEnricher.lookup] needs from its surroundings. The app passes the catalogue (merging duplicates as it goes); the background task passes plain stand-ins because it must not open the catalogue.
class EnrichHooks {
  // False once the entry was merged into another one.
  final bool Function(CatalogEntry e) alive;

  // Called after an entry gained titles or ids. Returns how many duplicates were folded in.
  final Future<int> Function(CatalogEntry e) changed;

  // Puts a source found by title search onto the entry.
  final Future<void> Function(CatalogEntry e, ScrapedManga m) addSource;

  const EnrichHooks({
    required this.alive,
    required this.changed,
    required this.addSource,
  });
}

class EnrichOutcome {
  final Map<String, EnrichFinding> findings;
  int viaMangaDex = 0;
  int viaAniList = 0;
  int viaSitePage = 0;
  int viaTitleSearch = 0;
  int merged = 0;

  EnrichOutcome(this.findings);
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

  static bool eligible(CatalogEntry e, int now) {
    if (e.enrichState == CatalogEntry.pending) return true;
    if (e.enrichState == CatalogEntry.done) return false;
    return e.enrichTries < _maxTries && now - e.enrichedAt > _retryAfterMs;
  }

  // Entries that arrived from MangaDex are already complete: no requests needed.
  static void settleMangaDexEntries(CatalogStore store) {
    final now = DateTime.now().millisecondsSinceEpoch;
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
  }

  // [priorityIds] are looked at first (e.g. the entries on the Discover page the user is viewing), then the most recently active entries.
  Future<EnrichResult> run({
    int limit = 40,
    int siteLimit = 15,
    int searchLimit = 5,
    List<String> priorityIds = const [],
    void Function(String message)? onProgress,
  }) async {
    if (_running) return const EnrichResult();
    _running = true;

    final store = CatalogStore.instance;
    await store.init();

    var outcome = EnrichOutcome({});
    var unmatched = 0;
    final touched = <String>[];

    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      settleMangaDexEntries(store);

      // Picks who to work on.
      final candidates = <CatalogEntry>[];
      final chosen = <String>{};
      for (final id in priorityIds) {
        final e = store.get(id);
        if (e != null && eligible(e, now) && chosen.add(e.id)) {
          candidates.add(e);
        }
      }
      final rest = store.all
          .where((e) => !chosen.contains(e.id) && eligible(e, now))
          .toList()
        ..sort((a, b) => b.activityAt.compareTo(a.activityAt));
      candidates.addAll(rest);
      final work = candidates.take(limit).toList();

      outcome = await lookup(
        work,
        siteLimit: siteLimit,
        searchLimit: searchLimit,
        onProgress: onProgress,
        hooks: EnrichHooks(
          alive: (e) => store.get(e.id) != null,
          changed: store.reconcile,
          // The new source may land on a duplicate entry; the caller's reconcile folds it back in.
          addSource: (e, m) async => store.upsertScraped(m),
        ),
      );

      // Record how each one ended up.
      for (final e in work) {
        if (store.get(e.id) == null) continue;
        if (recordOutcome(e)) unmatched++;
        store.touch(e);
        touched.add(e.id);
      }
    } finally {
      await store.flush();
      _running = false;
    }

        return EnrichResult(
      processed: touched.length,
      viaMangaDex: outcome.viaMangaDex,
      viaAniList: outcome.viaAniList,
      viaSitePage: outcome.viaSitePage,
      viaTitleSearch: outcome.viaTitleSearch,
      merged: outcome.merged,
      unmatched: unmatched,
    );
  }

  // The network half of enrichment. Works on [work] directly (each entry gets what is found, as it goes) and also records every result in a finding per entry, so the same results can be applied elsewhere later. Touches the catalogue only through [hooks].
  //
  // Order: MangaDex, then AniList, then (only for series MangaDex has no match for and that still lack details) a title search on the other sites, then the sites' own series pages, which now include any source the search just found.
  static Future<EnrichOutcome> lookup(
    List<CatalogEntry> work, {
    required EnrichHooks hooks,
    int siteLimit = 15,
    int searchLimit = 5,
    void Function(String message)? onProgress,
  }) async {
    final out = EnrichOutcome({for (final e in work) e.id: EnrichFinding(e.id)});
    bool alive(CatalogEntry e) => hooks.alive(e);

    // 1. MangaDex
    final triedMangaDex = <String>{};
    var n = 0;
    for (final e in work) {
      if (!alive(e) || e.mangadexId.isNotEmpty) continue;
      onProgress?.call('MangaDex ${++n}/${work.length}: ${e.title}');
      triedMangaDex.add(e.id);
      final m = await MangaDexMeta.lookup(e);
      if (m == null) continue;
      apply(e, m);
      out.findings[e.id]!.metas.add(m);
      out.viaMangaDex++;
      out.merged += await hooks.changed(e);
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
        apply(e, m);
        out.findings[e.id]!.metas.add(m);
        out.viaAniList++;
        out.merged += await hooks.changed(e);
      }
    }

    // 3. Title search on the other sites, for series MangaDex has no match for
    var searched = 0;
    for (final e in work) {
      if (searched >= searchLimit) break;
      if (!alive(e) || !triedMangaDex.contains(e.id)) continue;
      if (e.mangadexId.isNotEmpty) continue; // MangaDex did match
      if (e.genres.isNotEmpty && e.status.isNotEmpty) continue; // nothing missing
      if (!SourceFinder.canSearchOthers(e)) continue;

      searched++;
      onProgress?.call('Searching sites $searched/$searchLimit: ${e.title}');
      final found = await SourceFinder.findOnOtherSites(e);
      if (found.isEmpty) continue;
      for (final m in found) {
        await hooks.addSource(e, m);
        out.findings[e.id]!.sources.add(m);
      }
      out.viaTitleSearch += found.length;
      out.merged += await hooks.changed(e);
    }

    // 4. The sites' own series pages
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
        apply(e, m);
        out.findings[e.id]!.metas.add(m);
      }
      out.viaSitePage++;
      out.merged += await hooks.changed(e);
    }

    return out;
  }

  // Sets the state, try count and time from what the entry has now. Returns true when nothing usable was found.
  static bool recordOutcome(CatalogEntry e) {
    var unmatched = false;
    if (e.genres.isNotEmpty && e.status.isNotEmpty) {
      e.enrichState = CatalogEntry.done;
    } else if (e.genres.isNotEmpty ||
        e.status.isNotEmpty ||
        e.type.isNotEmpty) {
      e.enrichState = CatalogEntry.partial;
    } else {
      e.enrichState = CatalogEntry.unmatched;
      unmatched = true;
    }
    e.enrichTries++;
    e.enrichedAt = DateTime.now().millisecondsSinceEpoch;
    return unmatched;
  }

  static void apply(CatalogEntry e, MetaResult m) {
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
