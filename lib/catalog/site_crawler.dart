import 'dart:convert';

import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;

import '../models/scraped_manga.dart';
import '../services/scraper_service.dart';
import 'astro_props.dart';
import 'crawl_page.dart';
import 'json_path.dart';
import 'meta_providers.dart';
import 'release_time.dart';

export 'crawl_page.dart';

// Reads one page of a site's browse list, using the "browse" block of the gist (plus "listing" for HTML cards). Five shapes: mode "html" (the URL returns the listing page itself), "jsonHtml" (JSON whose htmlField holds the card markup, like Mgeko), "astro" (the data sits in an Astro island's props, like Asura), "nextdata" (the data sits in a Next.js page's __NEXT_DATA__ script, like Flame) and "json" (a plain JSON API). "singlePage": true marks a listing that has no pages: page 1 is read, every later page counts as past the end.
class SiteCrawler {
  static const Map<String, String> _headers = {
    'User-Agent': 'Mozilla/5.0',
    'Accept': 'text/html,application/json;q=0.9,*/*;q=0.8',
  };

  // [template] overrides the site's default browse URL, e.g. a search URL. [vars] fills extra {placeholders}. Returns null when the request fails or the site has no browse config; an empty page means the list has ended.
  static Future<CrawlPage?> fetch(
    String site,
    int page, {
    String? template,
    Map<String, String> vars = const {},
  }) async {
    final cfg = ScraperService.getSiteConfig(site);
    if (cfg == null) return null;
    if (cfg['type'] == 'mangadex') {
      return MangaDexMeta.fetchPage(site, page, cfg);
    }

    final browse = cfg['browse'];
    if (browse is! Map) return null;
    final mode = (browse['mode'] ?? 'html').toString();

    final listing = cfg['listing'];
    final cards = mode == 'html' || mode == 'jsonHtml';
    if (cards && listing is! Map) return null;

    final tpl = (template ?? browse['urlTemplate'])?.toString() ?? '';
    if (tpl.isEmpty) return null;

    // A list that comes in one piece (and ignores ?page=): everything after page 1 is the end.
    if (template == null && browse['singlePage'] == true && page > 1) {
      return CrawlPage(items: const [], page: page);
    }

    var url = tpl.replaceAll('{page}', '$page');
    vars.forEach((k, v) {
      url = url.replaceAll('{$k}', Uri.encodeQueryComponent(v));
    });

    final uri = Uri.tryParse(url);
    if (uri == null) return null;

    final displayName = (cfg['displayName'] ?? site).toString();
    final scale = _number(
      browse['ratingScale'] ?? (listing is Map ? listing['ratingScale'] : null),
      10,
    );

    try {
      final res = await http
          .get(uri, headers: _headers)
          .timeout(const Duration(seconds: 15));

      // Most sites answer 404 for a page past the last one: that is the end of the list, not a failure.
      if (res.statusCode == 404) return CrawlPage(items: const [], page: page);
      if (res.statusCode != 200) return null;

      var body = utf8.decode(res.bodyBytes, allowMalformed: true);
      var totalPages = 0;
      var totalResults = 0;

      if (mode == 'astro') {
        final props =
            AstroProps.read(html_parser.parse(body), '${browse['island'] ?? ''}');
        return _fromItems(props, browse, uri, site, displayName, scale, page);
      }

      if (mode == 'json') {
        return _fromItems(
            jsonDecode(body), browse, uri, site, displayName, scale, page);
      }

      if (mode == 'nextdata') {
        final m = RegExp(
          r'<script id="__NEXT_DATA__"[^>]*>(.*?)</script>',
          dotAll: true,
        ).firstMatch(body);
        if (m == null) return null;
        return _fromItems(
            jsonDecode(m.group(1)!), browse, uri, site, displayName, scale, page);
      }

      if (mode == 'jsonHtml') {
        final j = jsonDecode(body);
        if (j is! Map) return null;
        body = (j[browse['htmlField'] ?? 'results_html'] ?? '').toString();
        totalPages = _asInt(j[browse['totalPagesField'] ?? 'num_pages']);
        totalResults = _asInt(j[browse['totalResultsField'] ?? 'total_results']);
      }

      final items = _parseCards(
        body,
        Map<String, dynamic>.from(listing as Map),
        uri,
        site,
        displayName,
        scale,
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

  static double _number(dynamic v, double fallback) {
    if (v is num) return v.toDouble();
    return double.tryParse(v?.toString() ?? '') ?? fallback;
  }

  // Puts a site's rating on the 0-10 scale. [scale] is the best score the site gives (5 for five-star sites, 10 for the rest).
  static double _scaled(double value, double scale) {
    if (value <= 0 || scale <= 0) return 0;
    return (value * 10 / scale).clamp(0.0, 10.0).toDouble();
  }

  // First number in a piece of text such as "⭐ 4.3" or "Rating 8.5/10".
  static double _ratingFrom(String text, double scale) {
    final m = RegExp(r'\d+(?:[.,]\d+)?').firstMatch(text);
    if (m == null) return 0;
    final v = double.tryParse(m.group(0)!.replaceAll(',', '.')) ?? 0;
    return _scaled(v, scale);
  }

  // JSON-shaped sites: the list sits at browse.listPath and browse.fields maps each series field to a path inside one item.
  static CrawlPage? _fromItems(
    dynamic root,
    Map browse,
    Uri base,
    String site,
    String displayName,
    double scale,
    int page,
  ) {
    if (root == null) return null;
    final list = JsonPath.get(root, (browse['listPath'] ?? '').toString());
    final fields = browse['fields'];
    if (list is! List || fields is! Map) return null;

    final items = <ScrapedManga>[];
    for (final item in list) {
      final m = _fromFields(item, fields, base, site, displayName, scale);
      if (m != null) items.add(m);
    }

    final totalPath = (browse['totalPagesPath'] ?? '').toString();
    return CrawlPage(
      items: items,
      page: page,
      totalPages: totalPath.isEmpty ? 0 : JsonPath.number(root, totalPath).toInt(),
    );
  }

  // A field spec is either a path ("genres.*.name") or a template with paths in braces ("https://site/series/{slug}"), for values the data only has in pieces. A template with any piece missing gives nothing.
  static String _text(dynamic item, String spec) {
    if (!spec.contains('{')) return JsonPath.text(item, spec);
    var missing = false;
    final out = spec.replaceAllMapped(RegExp(r'\{([^}]+)\}'), (m) {
      final v = JsonPath.text(item, m.group(1)!);
      if (v.isEmpty) missing = true;
      return v;
    });
    return missing ? '' : out;
  }

  // "42.00" -> "42" (some sites store chapter numbers as decimals).
  static String _chapterNumber(String raw) =>
      raw.replaceFirst(RegExp(r'\.0+$'), '');

  static ScrapedManga? _fromFields(
    dynamic item,
    Map f,
    Uri base,
    String site,
    String displayName,
    double scale,
  ) {
    String path(String key) => (f[key] ?? '').toString();
    String resolve(String raw) => raw.isEmpty ? '' : base.resolve(raw).toString();

    final title = _text(item, path('title'));
    final url = resolve(_text(item, path('url')));
    if (title.isEmpty || url.isEmpty) return null;

    return ScrapedManga(
      title: title,
      coverUrl: resolve(_text(item, path('cover'))),
      sourceUrl: url,
      chapterUrl: url,
      latestChapter: _chapterNumber(_text(item, path('latestChapter'))),
      description: _text(item, path('description')),
      sourceSite: site,
      sourceDisplayName: displayName,
      altTitles: JsonPath.strings(item, path('altTitles')),
      genres: JsonPath.strings(item, path('genres')),
      status: _text(item, path('status')),
      type: _text(item, path('type')),
      referer: '${base.scheme}://${base.host}/',
      rating: _scaled(JsonPath.number(item, path('rating')), scale),
      ratingCount: JsonPath.number(item, path('ratingCount')).toInt(),
      latestAt: ReleaseTime.parse(_text(item, path('latestAt'))),
    );
  }

  // HTML-shaped sites: one element per series, with selectors from the gist's "listing" block.
  static List<ScrapedManga> _parseCards(
    String body,
    Map<String, dynamic> listing,
    Uri pageUri,
    String site,
    String displayName,
    double scale,
  ) {
    String sel(String key) => (listing[key] ?? '').toString();

    final itemSel = sel('itemSelector');
    final titleSel = sel('titleSelector');
    if (itemSel.isEmpty || titleSel.isEmpty) return [];

    final titleAttr = sel('titleAttribute');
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
      // The link can be a different element from the title (e.g. a title inside a link that also holds an alternate name).
      final linkEl =
          sel('urlSelector').isEmpty ? titleEl : item.querySelector(sel('urlSelector'));
      var sourceUrl = resolve(linkEl?.attributes['href'] ?? '');
      // "stripQuery": drop tracking parameters such as ?ref=browse so the same series always has one address.
      if (listing['stripQuery'] == true) sourceUrl = sourceUrl.split('?').first;
      if (title.isEmpty || sourceUrl.isEmpty) continue;

      var coverUrl = '';
      if (sel('coverSelector').isNotEmpty) {
        final el = item.querySelector(sel('coverSelector'));
        coverUrl = resolve(
            el?.attributes['data-src'] ?? el?.attributes['src'] ?? '');
      }

      var latestChapter = '';
      var chapterUrl = '';
      if (sel('chapterLinkSelector').isNotEmpty) {
        final el = item.querySelector(sel('chapterLinkSelector'));
        latestChapter = (el?.text ?? '')
            .replaceFirst(RegExp(r'^\s*chapter\s*', caseSensitive: false), '')
            .trim();
        chapterUrl = resolve(el?.attributes['href'] ?? '');

        // Some cards only carry the chapter number inside the link: read it from the href.
        if (sel('chapterHrefPattern').isNotEmpty) {
          try {
            final m = RegExp(sel('chapterHrefPattern'))
                .firstMatch(el?.attributes['href'] ?? '');
            if (m != null && m.groupCount >= 1) latestChapter = m.group(1) ?? '';
          } catch (_) {
            // bad pattern in the gist: keep the link text
          }
        }
      }

      String text(String key) => sel(key).isEmpty
          ? ''
          : (item.querySelector(sel(key))?.text.trim() ?? '');

      // A release time in the card: its text, or an attribute such as <time datetime="...">.
      var latestAt = 0;
      if (sel('timeSelector').isNotEmpty) {
        final el = item.querySelector(sel('timeSelector'));
        final raw = sel('timeAttribute').isNotEmpty
            ? el?.attributes[sel('timeAttribute')]
            : el?.text;
        latestAt = ReleaseTime.parse(raw ?? '');
      }

      out.add(ScrapedManga(
        title: title,
        coverUrl: coverUrl,
        sourceUrl: sourceUrl,
        chapterUrl: chapterUrl.isNotEmpty ? chapterUrl : sourceUrl,
        latestChapter: latestChapter,
        description: text('descriptionSelector'),
        sourceSite: site,
        sourceDisplayName: displayName,
        status: text('statusSelector'),
        type: text('typeSelector'),
        referer: referer,
        rating: _ratingFrom(text('ratingSelector'), scale),
        latestAt: latestAt,
      ));
    }
    return out;
  }
}