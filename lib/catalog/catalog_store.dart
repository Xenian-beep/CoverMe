import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

import '../models/scraped_manga.dart';
import '../services/scraper_service.dart';
import '../services/series_matcher.dart';
import 'catalog_entry.dart';
import 'taxonomy.dart';

enum CatalogSort { recent, title, sources, added, rating }

// Everything Discover can filter on. All sets hold canonical keys from
// [Taxonomy], never a site's raw wording.
class CatalogQuery {
  final String text;
  final Set<String> genres;
  final Set<String> excludeGenres;
  final Set<String> tags;
  final Set<String> types;
  final Set<String> statuses;
  final bool matchAllGenres;

  // Smallest average rating to show, in stars (0 = any).
  final double minStars;

  // When a genre/type/status filter is active, also let through entries
  // whose value is still unknown instead of hiding them.
  final bool includeUnknown;
  final CatalogSort sort;

  const CatalogQuery({
    this.text = '',
    this.genres = const {},
    this.excludeGenres = const {},
    this.tags = const {},
    this.types = const {},
    this.statuses = const {},
    this.matchAllGenres = false,
    this.minStars = 0,
    this.includeUnknown = false,
    this.sort = CatalogSort.recent,
  });

  bool get hasFilters =>
      text.trim().isNotEmpty ||
      genres.isNotEmpty ||
      excludeGenres.isNotEmpty ||
      tags.isNotEmpty ||
      types.isNotEmpty ||
      statuses.isNotEmpty ||
      minStars > 0;

  CatalogQuery copyWith({
    String? text,
    Set<String>? genres,
    Set<String>? excludeGenres,
    Set<String>? tags,
    Set<String>? types,
    Set<String>? statuses,
    bool? matchAllGenres,
    double? minStars,
    bool? includeUnknown,
    CatalogSort? sort,
  }) =>
      CatalogQuery(
        text: text ?? this.text,
        genres: genres ?? this.genres,
        excludeGenres: excludeGenres ?? this.excludeGenres,
        tags: tags ?? this.tags,
        types: types ?? this.types,
        statuses: statuses ?? this.statuses,
        matchAllGenres: matchAllGenres ?? this.matchAllGenres,
        minStars: minStars ?? this.minStars,
        includeUnknown: includeUnknown ?? this.includeUnknown,
        sort: sort ?? this.sort,
      );

  // Stable string for "remember which page I was on for this search".
  String get signature {
    List<String> s(Set<String> v) => v.toList()..sort();
    return [
      text.trim().toLowerCase(),
      s(genres).join(','),
      s(excludeGenres).join(','),
      s(tags).join(','),
      s(types).join(','),
      s(statuses).join(','),
      matchAllGenres,
      minStars,
      includeUnknown,
      sort.name,
    ].join('|');
  }
}

class CatalogPage {
  final List<CatalogEntry> items;
  final int page; // 1-based
  final int pageCount;
  final int total;

  const CatalogPage(this.items, this.page, this.pageCount, this.total);
}

class CatalogStats {
  final int total;
  final int withGenres;
  final int withStatus;
  final int withType;
  final Map<String, int> bySite;

  const CatalogStats(
      this.total, this.withGenres, this.withStatus, this.withType, this.bySite);
}

class CatalogStore {
  CatalogStore._();
  static final CatalogStore instance = CatalogStore._();

  static const String _boxName = 'catalogBox';
  static const String _metaBoxName = 'catalogMeta';

  // Sites dropped from the gist. When the app starts, their sources are removed from the catalogue and series that were only on them are deleted.
  static const List<String> retiredSites = ['manganato'];

  Box<String>? _box;
  Box<String>? _meta;

  final Map<String, CatalogEntry> _byId = {};
  final Map<String, String> _titleIdx = {}; // normalised title -> entry id
  final Map<String, String> _urlIdx = {}; // source url -> entry id
  final Map<String, String> _mdIdx = {}; // MangaDex id -> entry id
  final Map<int, String> _alIdx = {}; // AniList id -> entry id
  final Map<String, String> _searchKey = {}; // entry id -> searchable text
  final Set<String> _dirty = {};
  int _seq = 0;

  // Bumped after every flush so screens can refresh.
  final ValueNotifier<int> changes = ValueNotifier(0);

  // Bumped once after a latest-updates sync that brought something new into the top of the lists (a new series or a new chapter). Discover compares it to the value it last showed, so it can offer a refresh without moving anything on its own.
  final ValueNotifier<int> topUpdates = ValueNotifier(0);
  static const int topWindow = 60;
  int _pendingTop = 0;

  bool get isReady => _box != null;
  int get length => _byId.length;
  Iterable<CatalogEntry> get all => _byId.values;
  CatalogEntry? get(String id) => _byId[id];

  Future<void> init() async {
    if (_box != null) return;
    _box = await Hive.openBox<String>(_boxName);
    _meta = await Hive.openBox<String>(_metaBoxName);

    for (final key in _box!.keys) {
      final raw = _box!.get(key);
      if (raw == null) continue;
      try {
        final j = jsonDecode(raw);
        if (j is! Map) continue;
        final entry = CatalogEntry.fromJson(Map<String, dynamic>.from(j));
        if (entry.id.isEmpty || entry.title.isEmpty) continue;
        _byId[entry.id] = entry;
        _index(entry);
      } catch (_) {
        // skip one corrupt record rather than losing the whole catalogue
      }
    }

    await _pruneRetired();
  }

  Future<void> _pruneRetired() async {
    final retired = retiredSites.toSet();
    final affected = _byId.values
        .where((e) => e.sources.any((s) => retired.contains(s.site)))
        .toList();

    for (final e in affected) {
      e.sources.removeWhere((s) => retired.contains(s.site));

      if (e.sources.isEmpty) {
        _byId.remove(e.id);
        _searchKey.remove(e.id);
        _titleIdx.removeWhere((_, id) => id == e.id);
        _urlIdx.removeWhere((_, id) => id == e.id);
        _mdIdx.removeWhere((_, id) => id == e.id);
        _alIdx.removeWhere((_, id) => id == e.id);
        await _box?.delete(e.id);
        continue;
      }

      // The cover may have come from the dropped site: take another source's.
      if (retired.contains(e.coverSite)) {
        final withCover = e.sources.where((s) => s.coverUrl.isNotEmpty);
        e.coverUrl = withCover.isEmpty ? '' : withCover.first.coverUrl;
        e.coverSite = withCover.isEmpty ? '' : withCover.first.site;
      }
      _urlIdx.removeWhere((_, id) => id == e.id);
      _index(e);
      _dirty.add(e.id);
    }

    for (final site in retired) {
      await _meta?.delete('cursor:$site');
      await _meta?.delete('total:$site');
    }
    if (affected.isNotEmpty) await flush();
  }

  // ---------- small key/value store for crawl cursors etc. ----------

  // When the newest pages of the sites were last read successfully (ms since the epoch, 0 = never).
  int get lastLatestAt => int.tryParse(meta('latestAt') ?? '') ?? 0;

  Future<void> markLatest([int? at]) async {
    final t = at ?? DateTime.now().millisecondsSinceEpoch;
    if (t > lastLatestAt) await setMeta('latestAt', '$t');
  }

  String? meta(String key) => _meta?.get(key);

  Future<void> setMeta(String key, String value) async {
    await _meta?.put(key, value);
  }

  // ---------- indexing ----------

  void _index(CatalogEntry e) {
    // Very short titles are too generic to treat as "the same series".
    for (final t in SeriesMatcher.normalizedTitles(e.allTitles)) {
      if (t.length >= 3) _titleIdx[t] = e.id;
    }
    for (final s in e.sources) {
      if (s.url.isNotEmpty) _urlIdx[s.url] = e.id;
    }
    if (e.mangadexId.isNotEmpty) _mdIdx[e.mangadexId] = e.id;
    if (e.anilistId != 0) _alIdx[e.anilistId] = e.id;
    _searchKey[e.id] =
        SeriesMatcher.normalizedTitles(e.allTitles).join(' ');
  }

  String _newId() =>
      'c${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${_seq++}';

  // ---------- writing ----------

  // Finds the entry a scraped item belongs to (by source URL, then by any
  // normalised title) or creates a new one, then merges the item into it.
  //
  // [recencyRank] orders brand-new entries the way the site listed them:
  // 0 = top of the site's "latest" list, larger = further down.
  CatalogEntry upsertScraped(ScrapedManga m, {int recencyRank = 0, int? rank}) {
    var entry = _findFor(m);
    final isNew = entry == null;
    entry ??= CatalogEntry(
      id: _newId(),
      title: m.title,
      activityAt: DateTime.now().millisecondsSinceEpoch - recencyRank,
    );
    if (isNew) _byId[entry.id] = entry;

    final noteworthy = _mergeScraped(entry, m, rank);
    if (rank != null && rank < topWindow && (isNew || noteworthy)) {
      _pendingTop++;
    }
    _index(entry);
    _dirty.add(entry.id);
    return entry;
  }

  // Called after a latest-updates read: tells listeners once if the top of the lists changed.
  void publishTopUpdates() {
    if (_pendingTop == 0) return;
    _pendingTop = 0;
    topUpdates.value++;
  }

  // After a site's newest [n] positions were read again, series of that site that held one of those positions but weren't in it any more drop below the block (their old order is kept).
  void demoteUnseen(String site, Set<String> seen, int n) {
    for (final e in _byId.values) {
      if (seen.contains(e.id)) continue;
      var changed = false;
      for (final s in e.sources) {
        if (s.site == site && s.rank < n) {
          s.rank = n + s.rank;
          changed = true;
        }
      }
      if (changed) _dirty.add(e.id);
    }
  }

  CatalogEntry? _findFor(ScrapedManga m) {
    final byUrl = _urlIdx[m.sourceUrl];
    if (byUrl != null && _byId.containsKey(byUrl)) return _byId[byUrl];

    final mdId = _mangadexIdOf(m.sourceUrl);
    if (mdId.isNotEmpty) {
      final id = _mdIdx[mdId];
      if (id != null && _byId.containsKey(id)) return _byId[id];
    }

    for (final t
        in SeriesMatcher.normalizedTitles([m.title, ...m.altTitles])) {
      if (t.length < 3) continue;
      final id = _titleIdx[t];
      if (id != null && _byId.containsKey(id)) return _byId[id];
    }
    return null;
  }

  static String _mangadexIdOf(String url) {
    final m = RegExp(r'mangadex\.org/title/([0-9a-fA-F\-]{36})').firstMatch(url);
    return m?.group(1) ?? '';
  }

  // Returns true when something the top of Discover cares about changed: a source reported a new latest chapter, or this series just moved into the newest block of its site's list.
  bool _mergeScraped(CatalogEntry e, ScrapedManga m, int? rank) {
    var noteworthy = false;
    if (e.title.isEmpty) e.title = m.title;

    final mdId = _mangadexIdOf(m.sourceUrl);
    if (mdId.isNotEmpty && e.mangadexId.isEmpty) e.mangadexId = mdId;

    final knownTitles = SeriesMatcher.normalizedTitles(e.allTitles).toSet();
    for (final t in [m.title, ...m.altTitles]) {
      final n = SeriesMatcher.normalizeTitle(t);
      if (n.isNotEmpty && knownTitles.add(n)) e.altTitles.add(t.trim());
    }

    if (e.coverUrl.isEmpty && m.coverUrl.isNotEmpty) {
      e.coverUrl = m.coverUrl;
      e.coverSite = m.sourceSite;
    }

    e.description = betterDescription(e.description, m.description);

    final c = Taxonomy.classify(m.genres);
    e.genres.addAll(c.genres);
    e.tags.addAll(c.tags);
    if (c.genres.isNotEmpty) e.provenance.putIfAbsent('genres', () => m.sourceSite);

    final type = m.type.isNotEmpty ? Taxonomy.key(m.type) : c.type;
    if (e.type.isEmpty && Taxonomy.typeWords.contains(type)) {
      e.type = type;
      e.provenance['type'] = m.sourceSite;
    }

    final status = Taxonomy.status(m.status);
    if (e.status.isEmpty && status.isNotEmpty) {
      e.status = status;
      e.provenance['status'] = m.sourceSite;
    }

    final existing = e.sources.where((s) => s.url == m.sourceUrl);
    if (existing.isEmpty) {
      e.sources.add(CatalogSource(
        site: m.sourceSite,
        url: m.sourceUrl,
        latestChapter: m.latestChapter,
        coverUrl: m.coverUrl,
        rating: m.rating,
        ratingCount: m.ratingCount,
        rank: rank ?? CatalogSource.unranked,
        latestAt: m.latestAt,
      ));
    } else {
      final s = existing.first;
      var updated = false; // moved up its list or got a new chapter
      if (rank != null) {
        if (rank < topWindow && s.rank >= topWindow) noteworthy = true;
        if (s.rank != CatalogSource.unranked && s.rank - rank >= 3) updated = true;
        s.rank = rank;
      }
      if (m.rating > 0) {
        s.rating = m.rating;
        s.ratingCount = m.ratingCount;
      }
      if (m.latestChapter.isNotEmpty && m.latestChapter != s.latestChapter) {
        s.latestChapter = m.latestChapter;
        e.activityAt = DateTime.now().millisecondsSinceEpoch;
        noteworthy = true;
        updated = true;
      }
      // The listing's own time wins; without one, a series that looks updated needs its time read again.
      if (m.latestAt > 0) {
        s.latestAt = m.latestAt;
      } else if (updated) {
        s.latestAt = 0;
      }
      if (s.coverUrl.isEmpty) s.coverUrl = m.coverUrl;
      s.seenAt = DateTime.now().millisecondsSinceEpoch;
    }
    return noteworthy;
  }

  static bool _truncated(String d) => d.endsWith('…') || d.endsWith('...');

  static String betterDescription(String current, String candidate) {
    final cand = candidate
        .replaceAll(RegExp(r'<[^>]*>'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (cand.isEmpty) return current;
    if (current.isEmpty) return cand;

    final curCut = _truncated(current);
    final candCut = _truncated(cand);
    if (curCut && !candCut) return cand;
    if (curCut == candCut && cand.length > current.length) return cand;
    return current;
  }

  // Folds [drop] into [keep] (they turned out to be the same series) and
  // removes [drop] from the catalogue.
  Future<void> merge(CatalogEntry keep, CatalogEntry drop) async {
    if (identical(keep, drop) || keep.id == drop.id) return;

    for (final t in drop.allTitles) {
      final n = SeriesMatcher.normalizeTitle(t);
      final known = SeriesMatcher.normalizedTitles(keep.allTitles).toSet();
      if (n.isNotEmpty && !known.contains(n)) keep.altTitles.add(t);
    }
    for (final s in drop.sources) {
      if (!keep.sources.any((k) => k.url == s.url)) keep.sources.add(s);
    }
    keep.genres.addAll(drop.genres);
    keep.tags.addAll(drop.tags);
    if (keep.type.isEmpty) keep.type = drop.type;
    if (keep.status.isEmpty) keep.status = drop.status;
    if (keep.coverUrl.isEmpty) {
      keep.coverUrl = drop.coverUrl;
      keep.coverSite = drop.coverSite;
    }
    keep.description = betterDescription(keep.description, drop.description);
    if (keep.mangadexId.isEmpty) keep.mangadexId = drop.mangadexId;
    if (keep.anilistId == 0) keep.anilistId = drop.anilistId;
    if (drop.activityAt > keep.activityAt) keep.activityAt = drop.activityAt;
    if (drop.createdAt < keep.createdAt) keep.createdAt = drop.createdAt;

    _byId.remove(drop.id);
    _searchKey.remove(drop.id);
    _titleIdx.removeWhere((_, id) => id == drop.id);
    _urlIdx.removeWhere((_, id) => id == drop.id);
    _mdIdx.removeWhere((_, id) => id == drop.id);
    _alIdx.removeWhere((_, id) => id == drop.id);
    _dirty.remove(drop.id);
    await _box?.delete(drop.id);

    _index(keep);
    _dirty.add(keep.id);
  }

  // After an entry gains new alternate names or provider ids, folds in any
  // other entry that is now clearly the same series. Returns how many were
  // merged. Call this BEFORE re-indexing the entry's new titles.
  Future<int> reconcile(CatalogEntry e) async {
    final dups = <CatalogEntry>{};

    for (final t in SeriesMatcher.normalizedTitles(e.allTitles)) {
      if (t.length < 3) continue;
      final id = _titleIdx[t];
      if (id != null && id != e.id && _byId[id] != null) dups.add(_byId[id]!);
    }
    if (e.mangadexId.isNotEmpty) {
      final id = _mdIdx[e.mangadexId];
      if (id != null && id != e.id && _byId[id] != null) dups.add(_byId[id]!);
    }
    if (e.anilistId != 0) {
      final id = _alIdx[e.anilistId];
      if (id != null && id != e.id && _byId[id] != null) dups.add(_byId[id]!);
    }

    for (final d in dups) {
      await merge(e, d);
    }
    _index(e);
    _dirty.add(e.id);
    return dups.length;
  }

  // Average rating (0-10) of the catalogue entries these source URLs belong to, or 0 when none are known. Lets the library show the same stars Discover does.
  double ratingForUrls(Iterable<String> urls) {
    final seen = <String>{};
    var total = 0.0;
    var count = 0;
    for (final u in urls) {
      final id = _urlIdx[u];
      if (id == null || !seen.add(id)) continue;
      final r = _byId[id]?.rating ?? 0;
      if (r > 0) {
        total += r;
        count++;
      }
    }
    return count == 0 ? 0 : total / count;
  }

  // Sources of [site] in the newest block of its list that have no release time yet, newest first. Sources already tried without luck (-1) are left alone until they move up the list again.
  List<(CatalogEntry, CatalogSource)> needingTime(String site, {int limit = 10}) {
    final out = <(CatalogEntry, CatalogSource)>[];
    for (final e in _byId.values) {
      for (final s in e.sources) {
        if (s.site == site && s.latestAt == 0 && s.rank < topWindow) {
          out.add((e, s));
        }
      }
    }
    out.sort((a, b) => a.$2.rank.compareTo(b.$2.rank));
    return out.take(limit).toList();
  }

  // Entries whose sources haven't been re-checked for a while: the ones on screen first, then whichever has waited longest.
  List<CatalogEntry> dueForSourceCheck({
    int limit = 3,
    List<String> priorityIds = const [],
  }) {
    final out = <CatalogEntry>[];
    final chosen = <String>{};

    for (final id in priorityIds) {
      final e = _byId[id];
      if (e != null && e.sourcesDue && chosen.add(id)) out.add(e);
      if (out.length >= limit) return out;
    }

    final rest = _byId.values
        .where((e) => e.sourcesDue && !chosen.contains(e.id))
        .toList()
      ..sort((a, b) => a.sourcesCheckedAt.compareTo(b.sourcesCheckedAt));
    out.addAll(rest.take(limit - out.length));
    return out;
  }

  // Marks an entry as changed so the next [flush] saves it.
  void touch(CatalogEntry e) {
    _index(e);
    _dirty.add(e.id);
  }

  // Writes every changed entry to disk in one batch.
  Future<void> flush() async {
    if (_dirty.isEmpty || _box == null) return;
    final batch = <String, String>{
      for (final id in _dirty)
        if (_byId[id] != null) id: jsonEncode(_byId[id]!.toJson()),
    };
    _dirty.clear();
    await _box!.putAll(batch);
    changes.value++;
  }

  // ---------- reading ----------

  CatalogStats stats() {
    var g = 0, s = 0, t = 0;
    final bySite = <String, int>{};
    for (final e in _byId.values) {
      if (e.genres.isNotEmpty) g++;
      if (e.status.isNotEmpty) s++;
      if (e.type.isNotEmpty) t++;
      for (final src in e.sources) {
        bySite[src.site] = (bySite[src.site] ?? 0) + 1;
      }
    }
    return CatalogStats(_byId.length, g, s, t, bySite);
  }

  // Runs a query and returns the matching ids in display order. Keep this
  // list as the "snapshot" for paging so pages don't shift while the
  // catalogue grows during a sync.
  List<String> query(CatalogQuery q) {
    final tokens = SeriesMatcher.normalizeTitle(q.text)
        .split(' ')
        .where((t) => t.isNotEmpty)
        .toList();

    final out = <CatalogEntry>[];
    for (final e in _byId.values) {
      if (tokens.isNotEmpty) {
        final hay = _searchKey[e.id] ?? '';
        if (!tokens.every(hay.contains)) continue;
      }

      if (q.types.isNotEmpty) {
        final ok = e.type.isEmpty ? q.includeUnknown : q.types.contains(e.type);
        if (!ok) continue;
      }
      if (q.statuses.isNotEmpty) {
        final ok =
            e.status.isEmpty ? q.includeUnknown : q.statuses.contains(e.status);
        if (!ok) continue;
      }
      if (q.genres.isNotEmpty) {
        if (e.genres.isEmpty) {
          if (!q.includeUnknown) continue;
        } else {
          final ok = q.matchAllGenres
              ? e.genres.containsAll(q.genres)
              : e.genres.any(q.genres.contains);
          if (!ok) continue;
        }
      }
      if (q.excludeGenres.isNotEmpty && e.genres.any(q.excludeGenres.contains)) {
        continue;
      }
      if (q.tags.isNotEmpty && !e.tags.containsAll(q.tags)) continue;
      if (q.minStars > 0) {
        final r = e.rating;
        if (r <= 0) {
          if (!q.includeUnknown) continue;
        } else if (r / 2 < q.minStars) {
          continue;
        }
      }

      out.add(e);
    }

    int byTitle(CatalogEntry a, CatalogEntry b) =>
        a.title.toLowerCase().compareTo(b.title.toLowerCase());

    switch (q.sort) {
      case CatalogSort.recent:
        // The combined latest feed: each site's own newest-first list, taken in turns, so page 1 holds every site's newest releases instead of whichever site uploads most often. Series no site has placed yet follow at the end.
        final siteIndex = {
          for (var i = 0; i < ScraperService.supportedSites.length; i++)
            ScraperService.supportedSites[i]: i,
        };
        final groups = <String, List<CatalogEntry>>{};
        final unplaced = <CatalogEntry>[];
        for (final e in out) {
          final site = e.feedSource?.site ?? '';
          if (site.isEmpty) {
            unplaced.add(e);
          } else {
            (groups[site] ??= []).add(e);
          }
        }

        // Inside one site: by its own list position, or by newest time for a site that gives times but no order.
        int withinSite(CatalogEntry a, CatalogEntry b) {
          final sa = a.feedSource!, sb = b.feedSource!;
          final ra = sa.rank < CatalogSource.unranked;
          final rb = sb.rank < CatalogSource.unranked;
          if (ra != rb) return ra ? -1 : 1;
          final c = ra ? sa.rank.compareTo(sb.rank) : sb.latestAt.compareTo(sa.latestAt);
          return c != 0 ? c : a.id.compareTo(b.id);
        }

        for (final g in groups.values) {
          g.sort(withinSite);
        }
        final siteOrder = groups.keys.toList()
          ..sort((a, b) => (siteIndex[a] ?? 999).compareTo(siteIndex[b] ?? 999));

        final merged = <CatalogEntry>[];
        for (var i = 0;; i++) {
          var any = false;
          for (final site in siteOrder) {
            final g = groups[site]!;
            if (i < g.length) {
              merged.add(g[i]);
              any = true;
            }
          }
          if (!any) break;
        }
        unplaced.sort((a, b) {
          final c = b.activityAt.compareTo(a.activityAt);
          return c != 0 ? c : a.id.compareTo(b.id);
        });
        out
          ..clear()
          ..addAll(merged)
          ..addAll(unplaced);
      case CatalogSort.title:
        out.sort((a, b) {
          final c = byTitle(a, b);
          return c != 0 ? c : a.id.compareTo(b.id);
        });
      case CatalogSort.sources:
        out.sort((a, b) {
          final c = b.sources.length.compareTo(a.sources.length);
          if (c != 0) return c;
          final d = b.activityAt.compareTo(a.activityAt);
          return d != 0 ? d : a.id.compareTo(b.id);
        });
      case CatalogSort.added:
        out.sort((a, b) {
          final c = b.createdAt.compareTo(a.createdAt);
          return c != 0 ? c : a.id.compareTo(b.id);
        });
      case CatalogSort.rating:
        out.sort((a, b) {
          final c = b.rating.compareTo(a.rating);
          if (c != 0) return c;
          final d = b.sources.length.compareTo(a.sources.length);
          return d != 0 ? d : a.id.compareTo(b.id);
        });
    }
    return out.map((e) => e.id).toList();
  }

  // Slices one page out of a snapshot produced by [query].
  CatalogPage pageOf(List<String> ids, int page, {int size = 24}) {
    final pageCount = ids.isEmpty ? 1 : ((ids.length + size - 1) ~/ size);
    final p = page.clamp(1, pageCount).toInt();
    final start = (p - 1) * size;
    final end = (start + size) > ids.length ? ids.length : start + size;
    final items = <CatalogEntry>[
      for (final id in ids.sublist(start, end))
        if (_byId[id] != null) _byId[id]!,
    ];
    return CatalogPage(items, p, pageCount, ids.length);
  }
}