// One place a series can be read: a site plus that site's URL for it.
class CatalogSource {
  // Rank of a source the site's latest-updates list hasn't placed yet: sorts after every ranked one.
  static const int unranked = 1 << 30;

  final String site;
  final String url;
  String latestChapter;
  String coverUrl;
  int seenAt;

  // This site's rating on a 0-10 scale; 0 means the site gives none.
  double rating;
  int ratingCount;

  // Position in the site's latest-updates list when last seen (0 = newest).
  int rank;

  // When this site's newest chapter came out (ms since the epoch). 0 = not known yet, -1 = looked for and the site doesn't say.
  int latestAt;

  CatalogSource({
    required this.site,
    required this.url,
    this.latestChapter = '',
    this.coverUrl = '',
    this.rating = 0,
    this.ratingCount = 0,
    this.rank = unranked,
    this.latestAt = 0,
    int? seenAt,
  }) : seenAt = seenAt ?? DateTime.now().millisecondsSinceEpoch;

  Map<String, dynamic> toJson() => {
        's': site,
        'u': url,
        'c': latestChapter,
        'i': coverUrl,
        't': seenAt,
        'r': rating,
        'rc': ratingCount,
        'rk': rank,
        'la': latestAt,
      };

  factory CatalogSource.fromJson(Map<String, dynamic> j) => CatalogSource(
        site: (j['s'] ?? '').toString(),
        url: (j['u'] ?? '').toString(),
        latestChapter: (j['c'] ?? '').toString(),
        coverUrl: (j['i'] ?? '').toString(),
        seenAt: (j['t'] as num?)?.toInt(),
        rating: (j['r'] as num?)?.toDouble() ?? 0,
        ratingCount: (j['rc'] as num?)?.toInt() ?? 0,
        rank: (j['rk'] as num?)?.toInt() ?? CatalogSource.unranked,
        latestAt: (j['la'] as num?)?.toInt() ?? 0,
      );
}

// One series in the app's own catalogue, merged from every source that
// carries it. Filters and search run on this, never on a site's raw data.
class CatalogEntry {
  // enrichState values
  static const int pending = 0; // never looked up
  static const int partial = 1; // some metadata found, more could be
  static const int done = 2; // genres + status + type all known
  static const int unmatched = 3; // providers tried, nothing usable found

  final String id;
  String title;
  List<String> altTitles;
  String coverUrl;
  String coverSite; // which site's referer the cover needs
  String description;
  Set<String> genres; // canonical genre keys
  Set<String> tags; // cleaned free-form labels
  String type; // '' | manga | manhwa | manhua
  String status; // '' | ongoing | completed | hiatus | cancelled
  List<CatalogSource> sources;

  // Which provider supplied each field: {'genres': 'mangadex', ...}.
  // A value set by 'user' is never overwritten.
  Map<String, String> provenance;

  String mangadexId;
  int anilistId;
  int enrichState;
  int enrichTries;
  int enrichedAt;
  int createdAt;
  int activityAt; // last time a source reported something new

  // When other sites were last searched for this series, and how many checks in a row found nothing new.
  int sourcesCheckedAt;
  int sourceMisses;

  CatalogEntry({
    required this.id,
    required this.title,
    List<String>? altTitles,
    this.coverUrl = '',
    this.coverSite = '',
    this.description = '',
    Set<String>? genres,
    Set<String>? tags,
    this.type = '',
    this.status = '',
    List<CatalogSource>? sources,
    Map<String, String>? provenance,
    this.mangadexId = '',
    this.anilistId = 0,
    this.enrichState = pending,
    this.enrichTries = 0,
    this.enrichedAt = 0,
    int? createdAt,
    int? activityAt,
    int? sourcesCheckedAt,
    this.sourceMisses = 0,
  })  : altTitles = altTitles ?? [],
        genres = genres ?? {},
        tags = tags ?? {},
        sources = sources ?? [],
        provenance = provenance ?? {},
        createdAt = createdAt ?? DateTime.now().millisecondsSinceEpoch,
        activityAt = activityAt ?? DateTime.now().millisecondsSinceEpoch,
        sourcesCheckedAt =
            sourcesCheckedAt ?? DateTime.now().millisecondsSinceEpoch;

  // Primary title plus every alternate name.
  List<String> get allTitles => [title, ...altTitles];

  bool get hasMetadata => genres.isNotEmpty && status.isNotEmpty;

  // Average of the ratings the sources report (0-10 scale), or 0 when none do. Stars are this divided by 2.
  double get rating {
    final rated = sources.where((s) => s.rating > 0).toList();
    if (rated.isEmpty) return 0;
    return rated.fold<double>(0, (sum, s) => sum + s.rating) / rated.length;
  }

  int get ratedSourceCount => sources.where((s) => s.rating > 0).length;

  // Guessed gap between neighbours in a site's latest list, for sites that give no release time.
  static const int _guessGapMs = 15 * 60 * 1000;

  // Best guess of when this series' newest chapter came out. A site's own time wins; a site that only gives a position in its latest list is guessed from when it was last seen there, a bit earlier for every place down the list; with neither the series counts as 0 (unknown) and sorts last.
  int get effectiveLatest {
    var best = 0;
    for (final s in sources) {
      var t = s.latestAt;
      if (t <= 0 && s.rank < CatalogSource.unranked) {
        t = s.seenAt - s.rank * _guessGapMs;
      }
      if (t > best) best = t;
    }
    return best;
  }

  // The source that places this series in the combined latest feed: where it ranks best in its site's latest list; for a site that gives times but no order, the source with the newest time. Null when no site has placed it yet.
  CatalogSource? get feedSource {
    CatalogSource? best;
    for (final s in sources) {
      if (s.rank < CatalogSource.unranked && (best == null || s.rank < best.rank)) {
        best = s;
      }
    }
    if (best != null) return best;
    for (final s in sources) {
      if (s.latestAt > 0 && (best == null || s.latestAt > best.latestAt)) {
        best = s;
      }
    }
    return best;
  }

  // Best (lowest) position this series holds in any site's latest-updates list. Series no list has placed yet come out as CatalogSource.unranked.
  int get bestRank {
    var best = CatalogSource.unranked;
    for (final s in sources) {
      if (s.rank < best) best = s.rank;
    }
    return best;
  }

  // The site that holds that best position, so equal ranks from different sites can be taken in turns.
  String get bestRankSite {
    var best = CatalogSource.unranked;
    var site = '';
    for (final s in sources) {
      if (s.rank < best) {
        best = s.rank;
        site = s.site;
      }
    }
    return site;
  }

  // Wait 4 days after the first check, then 5, 6 and finally 7 while nothing new turns up.
  Duration get recheckAfter =>
      Duration(days: 4 + (sourceMisses > 3 ? 3 : sourceMisses));

  bool get sourcesDue =>
      DateTime.now().millisecondsSinceEpoch - sourcesCheckedAt >
      recheckAfter.inMilliseconds;

  Map<String, dynamic> toJson() => {
        'id': id,
        'ti': title,
        'al': altTitles,
        'cv': coverUrl,
        'cs': coverSite,
        'de': description,
        'ge': genres.toList(),
        'tg': tags.toList(),
        'ty': type,
        'st': status,
        'so': sources.map((s) => s.toJson()).toList(),
        'pv': provenance,
        'md': mangadexId,
        'an': anilistId,
        'es': enrichState,
        'et': enrichTries,
        'ea': enrichedAt,
        'ca': createdAt,
        'aa': activityAt,
        'sc': sourcesCheckedAt,
        'sm': sourceMisses,
      };

  factory CatalogEntry.fromJson(Map<String, dynamic> j) {
    List<String> strings(dynamic v) =>
        v is List ? v.map((e) => e.toString()).toList() : <String>[];

    return CatalogEntry(
      id: (j['id'] ?? '').toString(),
      title: (j['ti'] ?? '').toString(),
      altTitles: strings(j['al']),
      coverUrl: (j['cv'] ?? '').toString(),
      coverSite: (j['cs'] ?? '').toString(),
      description: (j['de'] ?? '').toString(),
      genres: strings(j['ge']).toSet(),
      tags: strings(j['tg']).toSet(),
      type: (j['ty'] ?? '').toString(),
      status: (j['st'] ?? '').toString(),
      sources: (j['so'] is List)
          ? (j['so'] as List)
              .whereType<Map>()
              .map((m) => CatalogSource.fromJson(Map<String, dynamic>.from(m)))
              .toList()
          : <CatalogSource>[],
      provenance: (j['pv'] is Map)
          ? (j['pv'] as Map)
              .map((k, v) => MapEntry(k.toString(), v.toString()))
          : <String, String>{},
      mangadexId: (j['md'] ?? '').toString(),
      anilistId: (j['an'] as num?)?.toInt() ?? 0,
      enrichState: (j['es'] as num?)?.toInt() ?? pending,
      enrichTries: (j['et'] as num?)?.toInt() ?? 0,
      enrichedAt: (j['ea'] as num?)?.toInt() ?? 0,
      createdAt: (j['ca'] as num?)?.toInt(),
      activityAt: (j['aa'] as num?)?.toInt(),
      sourcesCheckedAt:
          (j['sc'] as num?)?.toInt() ?? (j['ca'] as num?)?.toInt(),
      sourceMisses: (j['sm'] as num?)?.toInt() ?? 0,
    );
  }
}