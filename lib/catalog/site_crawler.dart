import 'dart:convert';

import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;

import '../models/scraped_manga.dart';
import '../services/scraper_service.dart';

class CrawlPage {
  final List<ScrapedManga> items;
  final int page;

  /// 0 when the site doesn't report it.
  final int totalPages;
  final int totalResults;

  const CrawlPage({
    required this.items,
    required this.page,
    this.totalPages = 0,
    this.totalResults = 0,
  });
}

/// Reads one page of a site's browse list, using the "browse" and "listing"
/// blocks from the gist. Two shapes are supported:
///   mode "html"     - the URL returns the listing page itself (MangaNato)
///   mode "jsonHtml" - the URL returns JSON whose [htmlField] holds the
///                     card markup (Mgeko)
class SiteCrawler {
  static const Map<String, String> _headers = {
    'User-Agent': 'Mozilla/5.0',
    'Accept': 'text/html,application/json;q=0.9,*/*;q=0.8',
  };

  /// [template] overrides the site's default browse URL, e.g. a facet URL
  /// like ".../genre/{value}?page={page}". [vars] fills extra {placeholders}.
  /// Returns null when the request fails or the site has no browse config.
  static Future<CrawlPage?> fetch(
    String site,
    int page, {
    String? template,
    Map<String, String> vars = const {},
  }) async {
    final cfg = ScraperService.getSiteConfig(site);
    if (cfg == null) return null;

    final browse = cfg['browse'];
    final listing = cfg['listing'];
    if (browse is! Map || listing is! Map) return null;

    final tpl = (template ?? browse['urlTemplate'])?.toString() ?? '';
    if (tpl.isEmpty) return null;

    var url = tpl.replaceAll('{page}', '$page');
    vars.forEach((k, v) {
      url = url.replaceAll('{$k}', Uri.encodeQueryComponent(v));
    });

    final uri = Uri.tryParse(url);
    if (uri == null) return null;

    final mode = (browse['mode'] ?? 'html').toString();
    final displayName = (cfg['displayName'] ?? site).toString();

    try {
      final res = await http
          .get(uri, headers: _headers)
          .timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) return null;

      var body = utf8.decode(res.bodyBytes, allowMalformed: true);
      var totalPages = 0;
      var totalResults = 0;

      if (mode == 'jsonHtml') {
        final j = jsonDecode(body);
        if (j is! Map) return null;
        body = (j[browse['htmlField'] ?? 'results_html'] ?? '').toString();
        totalPages = _asInt(j[browse['totalPagesField'] ?? 'num_pages']);
        totalResults = _asInt(j[browse['totalResultsField'] ?? 'total_results']);
      }

      final items = _parse(
        body,
        Map<String, dynamic>.from(listing),
        uri,
        site,
        displayName,
      );
      return CrawlPage(
        items: items,
        page: page,
        totalPages: totalPages,
        totalResults: totalResults,
      );
    } catch (_) {
      return null;
    }
  }

  static int _asInt(dynamic v) {
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '') ?? 0;
  }

  static List<ScrapedManga> _parse(
    String body,
    Map<String, dynamic> listing,
    Uri pageUri,
    String site,
    String displayName,
  ) {
    final itemSel = (listing['itemSelector'] ?? '').toString();
    final titleSel = (listing['titleSelector'] ?? '').toString();
    if (itemSel.isEmpty || titleSel.isEmpty) return [];

    final titleAttr = (listing['titleAttribute'] ?? '').toString();
    final coverSel = (listing['coverSelector'] ?? '').toString();
    final chapterSel = (listing['chapterLinkSelector'] ?? '').toString();
    final descSel = (listing['descriptionSelector'] ?? '').toString();
    final referer = '${pageUri.scheme}://${pageUri.host}/';

    String resolve(String raw) =>
        raw.isEmpty ? '' : pageUri.resolve(raw).toString();

    final document = html_parser.parse(body);
    final out = <ScrapedManga>[];

    for (final item in document.querySelectorAll(itemSel)) {
      final titleEl = item.querySelector(titleSel);
      if (titleEl == null) continue;

      final fromAttr =
          titleAttr.isEmpty ? null : titleEl.attributes[titleAttr]?.trim();
      final title = (fromAttr != null && fromAttr.isNotEmpty)
          ? fromAttr
          : titleEl.text.trim();
      final sourceUrl = resolve(titleEl.attributes['href'] ?? '');
      if (title.isEmpty || sourceUrl.isEmpty) continue;

      var coverUrl = '';
      if (coverSel.isNotEmpty) {
        final el = item.querySelector(coverSel);
        coverUrl = resolve(
            el?.attributes['data-src'] ?? el?.attributes['src'] ?? '');
      }

      var latestChapter = '';
      var chapterUrl = '';
      if (chapterSel.isNotEmpty) {
        final el = item.querySelector(chapterSel);
        latestChapter = el?.text.trim() ?? '';
        chapterUrl = resolve(el?.attributes['href'] ?? '');
      }

      var description = '';
      if (descSel.isNotEmpty) {
        description = item.querySelector(descSel)?.text.trim() ?? '';
      }

      out.add(ScrapedManga(
        title: title,
        coverUrl: coverUrl,
        sourceUrl: sourceUrl,
        chapterUrl: chapterUrl.isNotEmpty ? chapterUrl : sourceUrl,
        latestChapter: latestChapter,
        description: description,
        sourceSite: site,
        sourceDisplayName: displayName,
        referer: referer,
      ));
    }
    return out;
  }
}