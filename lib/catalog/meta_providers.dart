import 'dart:convert';
import 'dart:math' show min;

import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;

import '../models/scraped_manga.dart';
import '../services/scraper_service.dart';
import '../services/series_matcher.dart';
import 'catalog_entry.dart';
import 'crawl_page.dart';
import 'release_time.dart';
import 'taxonomy.dart';

// What one provider knows about one series, in raw form. The enricher runs
// [labels] through [Taxonomy] before anything is stored.
class MetaResult {
  // 'mangadex' | 'anilist' | 'site:<siteKey>'
  final String provider;
  final List<String> labels; // raw genre / theme / tag names
  final String type; // canonical or ''
  final String status; // canonical or ''
  final List<String> altTitles;
  final String description;
  final String mangadexId;
  final int anilistId;

  const MetaResult({
    required this.provider,
    this.labels = const [],
    this.type = '',
    this.status = '',
    this.altTitles = const [],
    this.description = '',
    this.mangadexId = '',
    this.anilistId = 0,
  });

  // Written to a file by the background task and read back by the app.
  Map<String, dynamic> toJson() => {
        'p': provider,
        'l': labels,
        'ty': type,
        'st': status,
        'al': altTitles,
        'd': description,
        'md': mangadexId,
        'an': anilistId,
      };

  factory MetaResult.fromJson(Map<String, dynamic> j) {
    List<String> strings(dynamic v) =>
        v is List ? v.map((e) => e.toString()).toList() : <String>[];

    return MetaResult(
      provider: (j['p'] ?? '').toString(),
      labels: strings(j['l']),
      type: (j['ty'] ?? '').toString(),
      status: (j['st'] ?? '').toString(),
      altTitles: strings(j['al']),
      description: (j['d'] ?? '').toString(),
      mangadexId: (j['md'] ?? '').toString(),
      anilistId: (j['an'] as num?)?.toInt() ?? 0,
    );
  }
}

// True when any title in [a] equals any title in [b] after normalising.
// Titles under 3 characters are ignored: too generic to prove anything.
bool sameSeries(Iterable<String> a, Iterable<String> b) {
  final left =
      SeriesMatcher.normalizedTitles(a).where((t) => t.length >= 3).toSet();
  if (left.isEmpty) return false;
  for (final t in SeriesMatcher.normalizedTitles(b)) {
    if (t.length >= 3 && left.contains(t)) return true;
  }
  return false;
}

String _stripHtml(String s) => s
    .replaceAll(RegExp(r'<[^>]*>'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

// ---------------------------------------------------------------------------
// MangaDex
// ---------------------------------------------------------------------------

class MangaDexMeta {
  static const String _host = 'api.mangadex.org';
  static const Map<String, String> _headers = {
    'User-Agent': 'MangaTracker/1.0 (personal learning project)',
  };
  static const Duration _gap = Duration(milliseconds: 350);
  static DateTime _last = DateTime.fromMillisecondsSinceEpoch(0);

  static Future<dynamic> _getJson(Uri uri) async {
    final wait = _gap - DateTime.now().difference(_last);
    if (!wait.isNegative) await Future.delayed(wait);
    _last = DateTime.now();
    try {
      final res = await http
          .get(uri, headers: _headers)
          .timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) return null;
      return jsonDecode(utf8.decode(res.bodyBytes));
    } catch (_) {
      return null;
    }
  }

  static String _pick(dynamic map) {
    if (map is Map && map.isNotEmpty) {
      final en = map['en'];
      if (en != null) return en.toString();
      return map.values.first.toString();
    }
    return '';
  }

  static List<String> _titles(Map attrs) {
    final out = <String>[];
    final t = attrs['title'];
    if (t is Map) out.addAll(t.values.map((v) => v.toString()));
    for (final a in (attrs['altTitles'] as List? ?? [])) {
      if (a is Map) out.addAll(a.values.map((v) => v.toString()));
    }
    return out;
  }

  static MetaResult _meta(String id, Map attrs) {
    final labels = <String>[];
    for (final t in (attrs['tags'] as List? ?? [])) {
      if (t is! Map) continue;
      final a = t['attributes'];
      if (a is! Map) continue;
      final group = a['group'];
      if (group != 'genre' && group != 'theme' && group != 'format') continue;
      final name = a['name'];
      final en = name is Map ? name['en']?.toString() : null;
      if (en != null) labels.add(en);
    }
    final demo = attrs['publicationDemographic']?.toString() ?? '';
    if (demo.isNotEmpty) labels.add(demo);

    return MetaResult(
      provider: 'mangadex',
      labels: labels,
      type: Taxonomy.typeFromLanguage(attrs['originalLanguage']?.toString()),
      status: Taxonomy.status((attrs['status'] ?? '').toString()),
      altTitles: _titles(attrs),
      description: _pick(attrs['description']),
      mangadexId: id,
    );
  }

  // Searches MangaDex by title (then by up to two alternate names) and returns the first result whose normalised title matches exactly.
  static Future<Map?> _find(CatalogEntry e) async {
    final tries = <String>[
      e.title,
      ...e.altTitles.where((t) => t.trim().length >= 3).take(2),
    ];
    final seen = <String>{};

    for (final t in tries) {
      final q = t.trim();
      if (q.isEmpty || !seen.add(q.toLowerCase())) continue;

      final json = await _getJson(Uri.https(_host, '/manga', <String, dynamic>{
        'title': q,
        'limit': '5',
        'includes[]': ['cover_art'],
        'contentRating[]': ['safe', 'suggestive', 'erotica'],
        'order[relevance]': 'desc',
      }));
      final data = json is Map ? json['data'] : null;
      if (data is! List) continue;

      for (final item in data) {
        if (item is! Map) continue;
        final attrs = item['attributes'];
        final id = item['id']?.toString() ?? '';
        if (attrs is! Map || id.isEmpty) continue;
        if (sameSeries(e.allTitles, _titles(attrs))) return item;
      }
    }
    return null;
  }

  static Future<MetaResult?> lookup(CatalogEntry e) async {
    final item = await _find(e);
    if (item == null) return null;
    return _meta(item['id'].toString(), item['attributes'] as Map);
  }

  // The same search, returned as a source that can be added to the entry.
  static Future<ScrapedManga?> findSource(String site, CatalogEntry e) async {
    final item = await _find(e);
    if (item == null) return null;
    final cfg = ScraperService.getSiteConfig(site) ?? const <String, dynamic>{};
    final displayName = (cfg['displayName'] ?? 'MangaDex').toString();
    return _scraped(item, site, displayName);
  }

  // One page of MangaDex titles as catalogue input (100 per page, newest
  // chapter first). MangaDex only serves the first 10,000 results.
  static Future<CrawlPage?> fetchPage(
    String site,
    int page,
    Map<String, dynamic> cfg,
  ) async {
    const limit = 100;
    final langs = cfg['languages'] is List
        ? (cfg['languages'] as List).map((e) => e.toString()).toList()
        : <String>['en'];
    final displayName = (cfg['displayName'] ?? 'MangaDex').toString();

    final json = await _getJson(Uri.https(_host, '/manga', <String, dynamic>{
      'limit': '$limit',
      'offset': '${(page - 1) * limit}',
      'includes[]': ['cover_art'],
      'contentRating[]': ['safe', 'suggestive'],
      'hasAvailableChapters': 'true',
      'availableTranslatedLanguage[]': langs,
      'order[latestUploadedChapter]': 'desc',
    }));
    if (json is! Map) return null;
    final data = json['data'];
    if (data is! List) return null;

    final total = (json['total'] as num?)?.toInt() ?? 0;
    final reachable = total < 10000 ? total : 10000;
    final totalPages = (reachable + limit - 1) ~/ limit;

    final ratings = await _ratings([
      for (final m in data)
        if (m is Map && m['id'] != null) m['id'].toString(),
    ]);

    // The chapter MangaDex names as each title's newest upload, so the real release time can be read in one more request.
    final latestChapter = <String, String>{};
    for (final m in data) {
      if (m is! Map || m['id'] == null) continue;
      final a = m['attributes'];
      final ch = a is Map ? a['latestUploadedChapter']?.toString() : null;
      if (ch != null && ch.isNotEmpty) latestChapter[m['id'].toString()] = ch;
    }
    final times = await _chapterTimes(latestChapter.values.toList());

    final items = <ScrapedManga>[];
    for (final m in data) {
      final id = m is Map ? m['id']?.toString() : null;
      final s = _scraped(
        m,
        site,
        displayName,
        rating: ratings[id] ?? 0,
        latestAt: times[latestChapter[id]] ?? 0,
      );
      if (s != null) items.add(s);
    }
    return CrawlPage(
      items: items,
      page: page,
      totalPages: totalPages,
      totalResults: total,
    );
  }

  // Release time of up to 100 chapters in one request.
  static Future<Map<String, int>> _chapterTimes(List<String> ids) async {
    if (ids.isEmpty) return {};
    final json = await _getJson(Uri.https(
      _host,
      '/chapter',
      <String, dynamic>{'ids[]': ids, 'limit': '100'},
    ));
    final data = json is Map ? json['data'] : null;
    if (data is! List) return {};

    final out = <String, int>{};
    for (final c in data) {
      if (c is! Map) continue;
      final attrs = c['attributes'];
      if (attrs is! Map) continue;
      final t = ReleaseTime.parse(
          (attrs['publishAt'] ?? attrs['readableAt'] ?? '').toString());
      if (t > 0) out[c['id'].toString()] = t;
    }
    return out;
  }

  // MangaDex rating (0-10) for up to 100 titles in one request.
  static Future<Map<String, double>> _ratings(List<String> ids) async {
    if (ids.isEmpty) return {};
    final json = await _getJson(Uri.https(
      _host,
      '/statistics/manga',
      <String, dynamic>{'manga[]': ids},
    ));
    final stats = json is Map ? json['statistics'] : null;
    if (stats is! Map) return {};

    final out = <String, double>{};
    stats.forEach((id, v) {
      final r = v is Map ? v['rating'] : null;
      if (r is! Map) return;
      final value = (r['bayesian'] as num?) ?? (r['average'] as num?);
      if (value != null && value > 0) out[id.toString()] = value.toDouble();
    });
    return out;
  }

  static ScrapedManga? _scraped(
    dynamic m,
    String site,
    String displayName, {
    double rating = 0,
    int latestAt = 0,
  }) {
    if (m is! Map) return null;
    final id = m['id']?.toString() ?? '';
    final attrs = m['attributes'];
    if (id.isEmpty || attrs is! Map) return null;

    final title = _pick(attrs['title']);
    if (title.isEmpty) return null;

    var cover = '';
    for (final r in (m['relationships'] as List? ?? [])) {
      if (r is Map && r['type'] == 'cover_art') {
        final a = r['attributes'];
        final file = a is Map ? a['fileName'] : null;
        if (file != null) {
          cover = 'https://uploads.mangadex.org/covers/$id/$file.256.jpg';
        }
      }
    }

    final meta = _meta(id, attrs);
    final url = 'https://mangadex.org/title/$id';
    return ScrapedManga(
      title: title,
      coverUrl: cover,
      sourceUrl: url,
      chapterUrl: url,
      latestChapter: '',
      description: meta.description,
      sourceSite: site,
      sourceDisplayName: displayName,
      altTitles: meta.altTitles,
      genres: meta.labels,
      status: meta.status,
      type: meta.type,
      rating: rating,
      latestAt: latestAt,
    );
  }
}

// ---------------------------------------------------------------------------
// AniList
// ---------------------------------------------------------------------------

class AniListMeta {
  static const String _endpoint = 'https://graphql.anilist.co';

  // Docs say 90 requests/minute but the API has advertised 30, so stay
  // well under 30.
  static const Duration _gap = Duration(milliseconds: 2500);
  static DateTime _last = DateTime.fromMillisecondsSinceEpoch(0);
  static DateTime _blockedUntil = DateTime.fromMillisecondsSinceEpoch(0);

  static String _status(String? s) {
    switch (s) {
      case 'RELEASING':
        return 'ongoing';
      case 'FINISHED':
        return 'completed';
      case 'HIATUS':
        return 'hiatus';
      case 'CANCELLED':
        return 'cancelled';
      default:
        return '';
    }
  }

  // Looks up several entries per request (GraphQL aliases). Returns
  // entry id -> result for the ones that matched. Stops early if the API
  // asks us to slow down; the remaining entries are retried next run.
  static Future<Map<String, MetaResult>> lookupBatch(
    List<CatalogEntry> entries,
  ) async {
    final out = <String, MetaResult>{};
    for (var i = 0; i < entries.length; i += 5) {
      final chunk = entries.sublist(i, min(i + 5, entries.length));
      final r = await _query(chunk);
      if (r == null) break;
      out.addAll(r);
    }
    return out;
  }

  static Future<Map<String, MetaResult>?> _query(
    List<CatalogEntry> chunk,
  ) async {
    final now = DateTime.now();
    if (now.isBefore(_blockedUntil)) return null;
    final wait = _gap - now.difference(_last);
    if (!wait.isNegative) await Future.delayed(wait);
    _last = DateTime.now();

    final vars = <String, dynamic>{};
    final q = StringBuffer('query (');
    for (var i = 0; i < chunk.length; i++) {
      if (i > 0) q.write(', ');
      q.write('\$s$i: String');
      vars['s$i'] = chunk[i].title;
    }
    q.write(') { ');
    for (var i = 0; i < chunk.length; i++) {
      q.write('q$i: Page(perPage: 4) { media(search: \$s$i, type: MANGA) { '
          'id title { romaji english native } synonyms countryOfOrigin '
          'format status genres tags { name rank } '
          'description(asHtml: false) } } ');
    }
    q.write('}');

    try {
      final res = await http
          .post(
            Uri.parse(_endpoint),
            headers: const {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode({'query': q.toString(), 'variables': vars}),
          )
          .timeout(const Duration(seconds: 20));

      if (res.statusCode == 429) {
        final secs = int.tryParse(res.headers['retry-after'] ?? '') ?? 60;
        _blockedUntil = DateTime.now().add(Duration(seconds: secs));
        return null;
      }
      if (res.statusCode != 200) return null;

      final j = jsonDecode(utf8.decode(res.bodyBytes));
      final data = j is Map ? j['data'] : null;
      if (data is! Map) return null;

      final out = <String, MetaResult>{};
      for (var i = 0; i < chunk.length; i++) {
        final page = data['q$i'];
        final media = page is Map ? page['media'] : null;
        if (media is! List) continue;

        for (final m in media) {
          if (m is! Map) continue;
          if (m['format'] == 'NOVEL') continue; // light novels aren't comics

          final t = m['title'];
          final titles = <String>[
            if (t is Map) ...[
              t['romaji']?.toString() ?? '',
              t['english']?.toString() ?? '',
              t['native']?.toString() ?? '',
            ],
            ...((m['synonyms'] as List? ?? []).map((e) => e.toString())),
          ].where((s) => s.trim().isNotEmpty).toList();

          if (!sameSeries(chunk[i].allTitles, titles)) continue;

          final labels = <String>[
            ...((m['genres'] as List? ?? []).map((e) => e.toString())),
            for (final tag in (m['tags'] as List? ?? []))
              if (tag is Map && ((tag['rank'] as num?) ?? 0) >= 60)
                tag['name'].toString(),
          ];

          out[chunk[i].id] = MetaResult(
            provider: 'anilist',
            labels: labels,
            type: Taxonomy.typeFromCountry(m['countryOfOrigin']?.toString()),
            status: _status(m['status']?.toString()),
            altTitles: titles,
            description: _stripHtml((m['description'] ?? '').toString()),
            anilistId: (m['id'] as num?)?.toInt() ?? 0,
          );
          break;
        }
      }
      return out;
    } catch (_) {
      return null;
    }
  }
}

// ---------------------------------------------------------------------------
// The sites' own series pages (driven by the gist's "series" block)
// ---------------------------------------------------------------------------

class SitePageMeta {
  static const Duration _gap = Duration(milliseconds: 800);
  static DateTime _last = DateTime.fromMillisecondsSinceEpoch(0);

  static bool canRead(CatalogEntry e) => e.sources.any((s) {
        final cfg = ScraperService.getSiteConfig(s.site);
        return cfg != null && cfg['series'] is Map;
      });

  // One result per source whose site has a "series" block and answered.
  static Future<List<MetaResult>> fetch(CatalogEntry e) async {
    final out = <MetaResult>[];
    for (final src in e.sources) {
      final cfg = ScraperService.getSiteConfig(src.site);
      final sc = cfg?['series'];
      if (sc is! Map) continue;
      final r = await _fetchOne(src, Map<String, dynamic>.from(sc));
      if (r != null) out.add(r);
    }
    return out;
  }

  static Future<MetaResult?> _fetchOne(
    CatalogSource src,
    Map<String, dynamic> sc,
  ) async {
    final uri = Uri.tryParse(src.url);
    if (uri == null || uri.host.isEmpty) return null;

    final wait = _gap - DateTime.now().difference(_last);
    if (!wait.isNegative) await Future.delayed(wait);
    _last = DateTime.now();

    try {
      final res = await http.get(uri, headers: {
        'User-Agent': 'Mozilla/5.0',
        'Referer': '${uri.scheme}://${uri.host}/',
      }).timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) return null;

      final doc = html_parser.parse(utf8.decode(res.bodyBytes, allowMalformed: true));
      String s(String key) => (sc[key] ?? '').toString();

      final labels = <String>[];
      if (s('genresSelector').isNotEmpty) {
        for (final el in doc.querySelectorAll(s('genresSelector'))) {
          final t = el.text.trim();
          if (t.isNotEmpty) labels.add(t);
        }
      }

      final alts = <String>[];
      if (s('altTitlesSelector').isNotEmpty) {
        final raw = doc.querySelector(s('altTitlesSelector'))?.text ?? '';
        final sep = s('altTitlesSeparator').isEmpty ? ',' : s('altTitlesSeparator');
        for (final part in raw.split(sep)) {
          final t = part.trim();
          if (t.isNotEmpty && t.toLowerCase() != 'updating') alts.add(t);
        }
      }

      var statusText = '';
      if (s('statusSelector').isNotEmpty) {
        statusText = doc.querySelector(s('statusSelector'))?.text.trim() ?? '';
      }
      if (statusText.isEmpty && s('statusLabel').isNotEmpty) {
        statusText = _byLabel(doc, s('statusLabel'));
      }

      var description = '';
      if (s('descriptionSelector').isNotEmpty) {
        description =
            _stripHtml(doc.querySelector(s('descriptionSelector'))?.text ?? '');
        final after = s('descriptionAfter');
        if (after.isNotEmpty && description.contains(after)) {
          description =
              description.substring(description.indexOf(after) + after.length).trim();
        }
      }

      final status = Taxonomy.status(statusText);
      if (labels.isEmpty && alts.isEmpty && status.isEmpty && description.isEmpty) {
        return null;
      }

      return MetaResult(
        provider: 'site:${src.site}',
        labels: labels,
        status: status,
        altTitles: alts,
        description: description,
      );
    } catch (_) {
      return null;
    }
  }

  // Finds an element whose text is exactly [label] (e.g. "Status:") and
  // returns the text of the element right after it.
  static String _byLabel(dynamic doc, String label) {
    for (final el in doc.querySelectorAll('p, dt, td, th, span, label, strong, b')) {
      if (el.text.trim() == label) {
        final v = el.nextElementSibling?.text.trim() ?? '';
        if (v.isNotEmpty) return v;
      }
    }
    return '';
  }
}