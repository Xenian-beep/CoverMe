import 'dart:convert';
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import '../models/chapter.dart';
import 'mangadex_service.dart';
import 'scraper_service.dart';
import 'update_checker_service.dart' show normalizeChapter;
import 'html_chapter_source.dart';

class SeriesInfo {
  final String description;
  final List<String> genres;
  final String status;

  const SeriesInfo({
    this.description = '',
    this.genres = const [],
    this.status = '',
  });
}

class SeriesDetailService {
  static const Map<String, String> _mdHeaders = {
    'User-Agent': 'CoverMe/1.0.0',
  };

  static Future<dynamic> _getJson(Uri uri, Map<String, String> headers) async {
    try {
      final res = await http
          .get(uri, headers: headers)
          .timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) return null;
      return jsonDecode(utf8.decode(res.bodyBytes));
    } catch (_) {
      return null;
    }
  }

  // The JSON a Next.js page carries in its __NEXT_DATA__ script.
  static Future<dynamic> _getNextData(Uri uri, Map<String, String> headers) async {
    try {
      final res = await http
          .get(uri, headers: headers)
          .timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) return null;
      final m = RegExp(
        r'<script id="__NEXT_DATA__"[^>]*>(.*?)</script>',
        dotAll: true,
      ).firstMatch(utf8.decode(res.bodyBytes, allowMalformed: true));
      return m == null ? null : jsonDecode(m.group(1)!);
    } catch (_) {
      return null;
    }
  }

  static String _pickLang(dynamic map) {
    if (map is Map && map.isNotEmpty) {
      final en = map['en'];
      if (en != null) return en.toString();
      return map.values.first.toString();
    }
    return '';
  }

  /// Languages the user prefers, in order (from every site's "languages" config).
  static List<String> preferredLanguages() {
    final out = <String>[];
    for (final site in ScraperService.supportedSites) {
      for (final l in ScraperService.siteLanguages(site)) {
        final code = l.toLowerCase();
        if (!out.contains(code)) out.add(code);
      }
    }
    return out.isEmpty ? ['en'] : out;
  }

  // ---------- description / genres / status ----------

  static Future<SeriesInfo?> fetchInfo(String site, String url) async {
    final cfg = ScraperService.getSiteConfig(site);
    if (cfg == null) return null;

    if (cfg['type'] == 'mangadex') {
      final id = MangaDexService.idFromUrl(url);
      if (id == null) return null;

      final json = await _getJson(
        Uri.https('api.mangadex.org', '/manga/$id'),
        _mdHeaders,
      );

      final Object? data = json is Map ? json['data'] : null;
      final Object? attrs = data is Map ? data['attributes'] : null;
      if (attrs is! Map) return null;

      final genres = <String>[];
      final tags = attrs['tags'];
      if (tags is List) {
        for (final t in tags) {
          if (t is! Map) continue;
          final a = t['attributes'];
          if (a is! Map) continue;
          if (a['group'] == 'genre' || a['group'] == 'theme') {
            final name = a['name'];
            final n = name is Map ? name['en']?.toString() : null;
            if (n != null) genres.add(n);
          }
        }
      }

      return SeriesInfo(
        description: _pickLang(attrs['description']),
        genres: genres,
        status: (attrs['status'] ?? '').toString(),
      );
    }

    final selector = (cfg['seriesPage'] as Map?)?['descriptionSelector']?.toString() ?? '';
    if (selector.isEmpty) return null;
    try {
      final res = await http.get(
        Uri.parse(url),
        headers: {'User-Agent': 'Mozilla/5.0'},
      ).timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) return null;
      final el = html_parser.parse(res.body).querySelector(selector);
      final text = el?.text.trim() ?? '';
      return text.isEmpty ? null : SeriesInfo(description: text);
    } catch (_) {
      return null;
    }
  }

  // ---------- chapters ----------

  // Chapters from every source, grouped by chapter number (newest first).
  static Future<List<ChapterGroup>> fetchChapters(
    List<({String site, String url})> sources,
  ) async {
    final results = await Future.wait(sources.map((s) => _fetchOne(s.site, s.url)));
    final versions = [for (final r in results) ...r];
    return _group(versions);
  }

  static Future<List<ChapterVersion>> _fetchOne(String site, String url) {
    if (ScraperService.siteType(site) == 'mangadex') {
      return _mangadexChapters(site, url);
    }
    return _htmlChapters(site, url);
  }

  static Future<List<ChapterVersion>> _mangadexChapters(String site, String seriesUrl) async {
    final id = MangaDexService.idFromUrl(seriesUrl);
    if (id == null) return [];
    final name = (ScraperService.getSiteConfig(site)?['displayName'] ?? 'MangaDex').toString();

    final out = <ChapterVersion>[];
    var offset = 0;
    var total = 1;

    for (var page = 0; page < 6 && offset < total; page++) {
      final json = await _getJson(
        Uri.https('api.mangadex.org', '/manga/$id/feed', {
          'limit': '500',
          'offset': '$offset',
          'order[chapter]': 'desc',
          'includeFuturePublishAt': '0',
        }),
        _mdHeaders,
      );
      if (json is! Map) break;

      total = (json['total'] as int?) ?? 0;
      final data = json['data'];
      if (data is! List || data.isEmpty) break;

      for (final c in data) {
        if (c is! Map) continue;
        final attrs = c['attributes'];
        if (attrs is! Map) continue;

        final external = attrs['externalUrl'] as String?;
        if ((attrs['pages'] ?? 0) == 0 && external == null) continue;

        out.add(ChapterVersion(
          rawNumber: (attrs['chapter'] ?? '').toString(),
          title: (attrs['title'] ?? '').toString(),
          language: (attrs['translatedLanguage'] ?? 'en').toString().toLowerCase(),
          url: external ?? 'https://mangadex.org/chapter/${c['id']}',
          sourceName: name,
        ));
      }
      offset += 500;
    }
    return out;
  }

  // Config-driven JSON chapter endpoint for scraped sites (Gist "chapters" segment). Returns [] when a site has none configured.
  static Future<List<ChapterVersion>> _htmlChapters(String site, String seriesUrl) async {
    final cfg = ScraperService.getSiteConfig(site);
    final ch = cfg?['chapters'];
    if (ch is! Map) return [];
    
    if (ch['mode'] == 'html') {
      return HtmlChapterSource.fetch(site, seriesUrl, Map<String, dynamic>.from(ch));
    }

    final seriesUri = Uri.tryParse(seriesUrl);
    if (seriesUri == null) return [];
    final segments = seriesUri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) return [];
    final slug = segments.last;

    final headers = {
      'User-Agent': 'Mozilla/5.0',
      'Referer': '${seriesUri.scheme}://${seriesUri.host}/',
    };

    dynamic json;
    if (ch['mode'] == 'nextdata') {
      // The chapters are in the series page's own __NEXT_DATA__ (Next.js sites like Flame).
      json = await _getNextData(seriesUri, headers);
    } else {
      final template = ch['urlTemplate']?.toString();
      if (template == null || template.isEmpty) return [];
      final endpoint = Uri.tryParse(template.replaceAll('{slug}', slug));
      if (endpoint == null) return [];
      json = await _getJson(endpoint, headers);
    }

    dynamic node = json;
    for (final key in (ch['listPath']?.toString() ?? '').split('.')) {
      if (key.isEmpty) continue;
      node = node is Map ? node[key] : null;
    }
    if (node is! List) return [];

    final numberField = ch['numberField']?.toString() ?? '';
    final titleField = ch['titleField']?.toString() ?? '';
    final slugField = ch['slugField']?.toString() ?? '';
    final urlField = ch['urlField']?.toString() ?? '';
    final urlTemplate = ch['chapterUrlTemplate']?.toString() ?? '';
    final language = (ch['language'] ?? 'en').toString().toLowerCase();
    final name = (cfg?['displayName'] ?? site).toString();

    final out = <ChapterVersion>[];
    for (final item in node) {
      if (item is! Map) continue;

      String url = '';
      if (urlField.isNotEmpty && item[urlField] != null) {
        url = seriesUri.resolve(item[urlField].toString()).toString();
      } else if (urlTemplate.isNotEmpty) {
        url = urlTemplate
            .replaceAll('{slug}', slug)
            .replaceAll('{chapterSlug}', item[slugField]?.toString() ?? '');
      }
      if (url.isEmpty) continue;

      var title = titleField.isEmpty ? '' : (item[titleField]?.toString() ?? '');
      title = title.replaceFirst(
        RegExp(r'^chapter\s*[\d.\-]+\s*:?\s*', caseSensitive: false),
        '',
      );

      out.add(ChapterVersion(
        rawNumber: item[numberField]?.toString() ?? '',
        title: title,
        language: language,
        url: url,
        sourceName: name,
      ));
    }
    return out;
  }

  static List<ChapterGroup> _group(List<ChapterVersion> versions) {
    final map = <String, ChapterGroup>{};

    for (final v in versions) {
      final key = normalizeChapter(v.rawNumber);
      final group = map.putIfAbsent(key, () => ChapterGroup(key));

      // Several scanlation groups can upload the same chapter+language: keeping one.
      final duplicate = group.versions.any(
        (x) => x.language == v.language && x.sourceName == v.sourceName,
      );
      if (duplicate) continue;

      group.versions.add(v);
      if (group.title.isEmpty && v.title.isNotEmpty) group.title = v.title;
    }

    final list = map.values.toList();
        list.sort((a, b) {
      final av = a.value;
      final bv = b.value;
      if (av == null && bv == null) return 0;
      if (av == null) return 1; // extras at the bottom
      if (bv == null) return -1;
      return bv.compareTo(av); // newest first
    });

    return list;
  }
}