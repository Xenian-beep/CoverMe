import 'dart:convert';
import 'package:http/http.dart' as http;
import '../models/discover_query.dart';
import '../models/scraped_manga.dart';

class MdTag {
  final String id;
  final String label;
  const MdTag(this.id, this.label);
}

class MangaDexService {
  static const String _host = 'api.mangadex.org';
  static const Map<String, String> _headers = {
    'User-Agent': 'MangaTracker/1.0 (personal learning project)',
  };
  static const Map<String, List<String>> _typeLangs = {
    'manga': ['ja'],
    'manhwa': ['ko'],
    'manhua': ['zh', 'zh-hk'],
  };

  static Map<String, MdTag>? _tagCache; 

  static Future<Map<String, dynamic>?> _getJson(Uri uri) async {
    try {
      final res = await http
          .get(uri, headers: _headers)
          .timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) return null;
      return jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  static String? idFromUrl(String url) =>
      RegExp(r'title/([0-9a-fA-F-]{36})').firstMatch(url)?.group(1);

  
  static Future<Map<String, MdTag>> loadTags() async {
    if (_tagCache != null) return _tagCache!;
    final json = await _getJson(Uri.https(_host, '/manga/tag'));
    final data = json?['data'] as List?;
    if (data == null) return {};

    final tags = <String, MdTag>{};
    for (final t in data) {
      final attrs = t['attributes'] as Map?;
      final group = attrs?['group'];
      if (group != 'genre' && group != 'theme') continue;
      final name = (attrs?['name'] as Map?)?['en']?.toString();
      if (name == null) continue;
      tags[name.toLowerCase()] = MdTag(t['id'] as String, name);
    }
    _tagCache = tags;
    return tags;
  }

  static String _pickLang(dynamic map) {
    if (map is Map && map.isNotEmpty) {
      final en = map['en'];
      if (en != null) return en.toString();
      return map.values.first.toString();
    }
    return '';
  }

  static String _typeFor(String? lang) {
    switch (lang) {
      case 'ja':
        return 'manga';
      case 'ko':
        return 'manhwa';
      case 'zh':
      case 'zh-hk':
        return 'manhua';
      default:
        return '';
    }
  }

  static Future<List<ScrapedManga>> search({
    required String siteKey,
    required String displayName,
    required DiscoverQuery query,
    List<String> languages = const ['en'],
    int limit = 40,
  }) async {
    final tags = await loadTags();
    final tagIds = <String>[];
    for (final g in query.genres) {
      final tag = tags[g];
      if (tag == null) return []; 
      tagIds.add(tag.id);
    }

    final params = <String, dynamic>{
      'limit': '$limit',
      'includes[]': ['cover_art'],
      'contentRating[]': ['safe', 'suggestive'],
      'hasAvailableChapters': 'true',
      'availableTranslatedLanguage[]': languages,
    };

    if (query.text.trim().isNotEmpty) {
      params['title'] = query.text.trim();
    } else {
      params['order[latestUploadedChapter]'] = 'desc';
    }
    if (tagIds.isNotEmpty) {
      params['includedTags[]'] = tagIds;
      params['includedTagsMode'] = query.matchAllGenres ? 'AND' : 'OR';
    }
    if (query.statuses.isNotEmpty) {
      params['status[]'] = query.statuses.toList();
    }
    if (query.types.isNotEmpty) {
      params['originalLanguage[]'] = [
        for (final t in query.types) ...(_typeLangs[t] ?? <String>[]),
      ];
    }

    final json = await _getJson(Uri.https(_host, '/manga', params));
    final data = json?['data'] as List?;
    if (data == null) return [];

    final out = <ScrapedManga>[];
    for (final m in data) {
      final parsed = _parse(m, siteKey, displayName);
      if (parsed != null) out.add(parsed);
    }
    return out;
  }

  static ScrapedManga? _parse(dynamic m, String siteKey, String displayName) {
    final id = m['id'] as String?;
    final attrs = m['attributes'] as Map?;
    if (id == null || attrs == null) return null;

    final title = _pickLang(attrs['title']);
    if (title.isEmpty) return null;

    final alts = <String>[];
    for (final a in (attrs['altTitles'] as List? ?? [])) {
      if (a is Map) alts.addAll(a.values.map((v) => v.toString()));
    }

    var cover = '';
    for (final r in (m['relationships'] as List? ?? [])) {
      if (r['type'] == 'cover_art') {
        final file = r['attributes']?['fileName'];
        if (file != null) {
          cover = 'https://uploads.mangadex.org/covers/$id/$file.256.jpg';
        }
      }
    }

    final genres = <String>[];
    for (final t in (attrs['tags'] as List? ?? [])) {
      final a = t['attributes'] as Map?;
      if (a?['group'] == 'genre' || a?['group'] == 'theme') {
        final n = (a?['name'] as Map?)?['en']?.toString();
        if (n != null) genres.add(n);
      }
    }

    final url = 'https://mangadex.org/title/$id';
    return ScrapedManga(
      title: title,
      coverUrl: cover,
      sourceUrl: url,
      chapterUrl: url,
      latestChapter: '',
      description: _pickLang(attrs['description']),
      sourceSite: siteKey,
      sourceDisplayName: displayName,
      altTitles: alts,
      genres: genres,
      status: (attrs['status'] ?? '').toString(),
      type: _typeFor(attrs['originalLanguage'] as String?),
    );
  }

  static Future<String?> fetchLatestChapter(
    String seriesUrl, {
    List<String> languages = const ['en'],
  }) async {
    final id = idFromUrl(seriesUrl);
    if (id == null) return null;

    final json = await _getJson(Uri.https(_host, '/manga/$id/feed', {
      'limit': '10',
      'order[chapter]': 'desc',
      'translatedLanguage[]': languages,
      'includeFuturePublishAt': '0',
    }));
    final data = json?['data'] as List?;
    if (data == null) return null;

    double? best;
    String? bestRaw;
    for (final c in data) {
      final raw = c['attributes']?['chapter'];
      final n = double.tryParse('$raw');
      if (n == null) continue;
      if (best == null || n > best) {
        best = n;
        bestRaw = raw.toString();
      }
    }
    return bestRaw;
  }

  static Future<String?> fetchFirstChapterUrl(
    String seriesUrl, {
    List<String> languages = const ['en'],
  }) async {
    final id = idFromUrl(seriesUrl);
    if (id == null) return null;

    final json = await _getJson(Uri.https(_host, '/manga/$id/feed', {
      'limit': '10',
      'order[chapter]': 'asc',
      'translatedLanguage[]': languages,
      'includeFuturePublishAt': '0',
    }));
    final data = json?['data'] as List?;
    if (data == null) return null;

    double? best;
    String? url;
    for (final c in data) {
      final attrs = c['attributes'] as Map?;
      final n = double.tryParse('${attrs?['chapter']}');
      if (n == null) continue;
      if (best == null || n < best) {
        best = n;
        url = (attrs?['externalUrl'] as String?) ??
            'https://mangadex.org/chapter/${c['id']}';
      }
    }
    return url;
  }
}