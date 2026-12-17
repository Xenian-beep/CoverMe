import 'dart:convert';

import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;

import '../models/chapter.dart';
import 'scraper_service.dart';

// Reads a chapter list straight from a site's HTML, for sites with no JSON chapter endpoint (like Mgeko). Driven by the "chapters" block in the gist when its mode is "html".
class HtmlChapterSource {
  static const Map<String, String> _headers = {'User-Agent': 'Mozilla/5.0'};

  static Future<List<ChapterVersion>> fetch(
    String site,
    String seriesUrl,
    Map<String, dynamic> ch,
  ) async {
    final selector = (ch['itemSelector'] ?? '').toString();
    final patternText = (ch['hrefPattern'] ?? '').toString();
    if (selector.isEmpty || patternText.isEmpty) return [];

    RegExp pattern;
    try {
      pattern = RegExp(patternText);
    } catch (_) {
      return []; // bad regex in the gist
    }

    final language = (ch['language'] ?? 'en').toString().toLowerCase();
    final name =
        (ScraperService.getSiteConfig(site)?['displayName'] ?? site).toString();

    // The full list can live on its own page; the series page may only have the newest chapters.
    final base = seriesUrl.endsWith('/') ? seriesUrl : '$seriesUrl/';
    final template = (ch['urlTemplate'] ?? '').toString();

    // "method": "POST" is for WordPress Madara sites, which hand the chapter list out from a POST to <series>/ajax/chapters/ instead of putting it in the page.
    final post = (ch['method'] ?? 'GET').toString().toUpperCase() == 'POST';
    final urls = <(String, bool)>[
      if (template.isNotEmpty) (template.replaceAll('{seriesUrl}', base), post),
      (seriesUrl, false),
    ];

    // First page that actually yields chapters wins.
    for (final (url, usePost) in urls) {
      final found =
          await _read(url, selector, pattern, language, name, post: usePost);
      if (found.isNotEmpty) return found;
    }
    return [];
  }

  static Future<List<ChapterVersion>> _read(
    String url,
    String selector,
    RegExp pattern,
    String language,
    String sourceName, {
    bool post = false,
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return [];

    try {
      final headers = {
        ..._headers,
        'Referer': '${uri.scheme}://${uri.host}/',
        if (post) 'X-Requested-With': 'XMLHttpRequest',
      };
      final res = await (post
              ? http.post(uri, headers: headers)
              : http.get(uri, headers: headers))
          .timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) return [];

      final doc =
          html_parser.parse(utf8.decode(res.bodyBytes, allowMalformed: true));

      final seen = <String>{};
      final out = <ChapterVersion>[];
      for (final el in doc.querySelectorAll(selector)) {
        final href = el.attributes['href'] ?? '';
        if (href.isEmpty) continue;

        final match = pattern.firstMatch(href);
        if (match == null || match.groupCount < 1) continue;

        final number = match.group(1) ?? '';
        final chapterUrl = uri.resolve(href).toString();
        if (number.isEmpty || !seen.add(chapterUrl)) continue;

        out.add(ChapterVersion(
          rawNumber: number,
          title: '',
          language: language,
          url: chapterUrl,
          sourceName: sourceName,
        ));
      }
      return out;
    } catch (_) {
      return [];
    }
  }
}