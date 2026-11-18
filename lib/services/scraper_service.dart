import 'package:http/http.dart' as http;
import 'package:html/parser.dart' as html_parser;
import 'package:html/dom.dart';
import '../models/discover_query.dart';
import '../models/scraped_manga.dart';
import 'mangadex_service.dart';
import 'scraper_config_service.dart';

class ScraperService {
  static Map<String, dynamic>? _rulesCache;

  static Future<void> initRules() async {
    _rulesCache = await ScraperConfigService.loadRules();
  }

  static List<String> get supportedSites => _rulesCache?.keys.toList() ?? [];

  static Map<String, dynamic>? getSiteConfig(String site) {
    final rule = _rulesCache?[site];
    return rule == null ? null : Map<String, dynamic>.from(rule);
  }

  // "html" (scraped) or "mangadex" (API).
  static String siteType(String site) =>
      (_rulesCache?[site]?['type'] ?? 'html').toString();

  static List<String> siteLanguages(String site) {
    final l = _rulesCache?[site]?['languages'];
    return l is List ? l.map((e) => e.toString()).toList() : ['en'];
  }

  // Headers for loading cover images from a site (hotlink protection). Uses "imageReferer" from the config if present, else the site's own origin.
  static Map<String, String> coverHeaders(String site) {
    final cfg = _rulesCache?[site];
    if (cfg == null || cfg['type'] == 'mangadex') return const {};

    final base = (cfg['imageReferer'] ?? cfg['defaultListingUrl'])?.toString();
    final uri = base == null ? null : Uri.tryParse(base);
    if (uri == null || uri.host.isEmpty) return const {};

    return {
      'Referer': '${uri.scheme}://${uri.host}/',
      'User-Agent': 'Mozilla/5.0',
    };
  }

  static Future<String?> fetchLatestChapter({
    required String url,
    required String sourceSite,
  }) async {
    _rulesCache ??= await ScraperConfigService.loadRules();

    final rule = _rulesCache?[sourceSite];
    if (rule == null) return null;

    if (rule['type'] == 'mangadex') {
      return MangaDexService.fetchLatestChapter(
        url,
        languages: siteLanguages(sourceSite),
      );
    }

    try {
      final response = await http.get(
        Uri.parse(url),
        headers: {'User-Agent': 'Mozilla/5.0'},
      );
      if (response.statusCode != 200) return null;

      final document = html_parser.parse(response.body);
      final String mode = rule['mode'] ?? 'cssSelector';

      if (mode == 'linkText') {
        final matchText = (rule['matchText'] ?? '').toString();
        final pattern = rule['hrefPattern'] ?? r'chapter-([\w\-\.]+)';
        final href = _findHrefByLinkText(document, matchText);
        if (href == null) return null;
        final match = RegExp(pattern).firstMatch(href);
        return match != null && match.groupCount >= 1 ? match.group(1) : null;
      } else if (mode == 'cssHref') {
        // First matching element's href run through hrefPattern. Used when the
        // link text carries changing noise (e.g. "5 hours ago").
        final pattern = rule['hrefPattern'] ?? r'chapter-([\w\-\.]+)';
        final List<dynamic> selectors = rule['selectors'] ?? [];
        for (final selector in selectors) {
          final href =
              document.querySelector(selector.toString())?.attributes['href'];
          if (href == null) continue;
          final match = RegExp(pattern).firstMatch(href);
          if (match != null && match.groupCount >= 1) return match.group(1);
        }
        return null;
      } else {
        return _extractBySelector(document, rule);
      }
    } catch (_) {
      return null;
    }
  }

  // Opens-at-chapter-1 link for a series page.
  static Future<String?> fetchFirstChapterUrl({
    required String seriesUrl,
    required String sourceSite,
  }) async {
    _rulesCache ??= await ScraperConfigService.loadRules();

    final rule = _rulesCache?[sourceSite];
    if (rule == null) return null;

    if (rule['type'] == 'mangadex') {
      return MangaDexService.fetchFirstChapterUrl(
        seriesUrl,
        languages: siteLanguages(sourceSite),
      );
    }

        final selector = (rule['firstChapterSelector'] ?? '').toString();
    final matchText = (rule['firstChapterMatchText'] ?? '').toString();
    if (selector.isEmpty && matchText.isEmpty) return null;

    try {
      final response = await http.get(
        Uri.parse(seriesUrl),
        headers: {'User-Agent': 'Mozilla/5.0'},
      );
      if (response.statusCode != 200) return null;

      final document = html_parser.parse(response.body);

      // A CSS selector wins when the gist has one; the href is resolved against the series URL.
      if (selector.isNotEmpty) {
        final href = document.querySelector(selector)?.attributes['href'];
        if (href != null && href.isNotEmpty) {
          return Uri.parse(seriesUrl).resolve(href).toString();
        }
      }
      return matchText.isEmpty ? null : _findHrefByLinkText(document, matchText);
    } catch (_) {
      return null;
    }
  }

  // Best-effort chapter URL by pattern (not verified against the site).
  static String buildChapterUrl({
    required String seriesUrl,
    required String chapterInput,
  }) {
    final base = seriesUrl.endsWith('/')
        ? seriesUrl.substring(0, seriesUrl.length - 1)
        : seriesUrl;
    return '$base/chapter-$chapterInput';
  }

  // Listing URL for a scraped site, or null when the site can't honor the query (scraped sites can't combine genres or filter by type/status).
  static String? listingUrlFor(String site, DiscoverQuery q) {
    final config = getSiteConfig(site);
    if (config == null) return null;
    if (q.types.isNotEmpty || q.statuses.isNotEmpty || q.genres.length > 1) {
      return null;
    }
    if (q.genres.isEmpty) return config['defaultListingUrl'] as String?;

    final slug = q.genres.first.toLowerCase().replaceAll(' ', '-');
    final known = (config['genres'] as List?)?.map((e) => e.toString()).toList() ?? [];
    if (!known.contains(slug)) return null;

    final template = config['genreUrlTemplate'];
    return template is String ? template.replaceAll('{genre}', slug) : null;
  }

  static Future<List<ScrapedManga>> fetchListing({
    required String listingUrl,
    required String sourceSite,
  }) async {
    _rulesCache ??= await ScraperConfigService.loadRules();

    final rule = _rulesCache?[sourceSite];
    final listingConfig = rule?['listing'];
    if (listingConfig == null) return [];

    final String itemSelector = listingConfig['itemSelector'] ?? '';
    final String titleSelector = listingConfig['titleSelector'] ?? '';
    final String coverSelector = listingConfig['coverSelector'] ?? '';
    final String chapterLinkSelector = listingConfig['chapterLinkSelector'] ?? '';
    final String descriptionSelector = listingConfig['descriptionSelector'] ?? '';
    final String displayName = rule?['displayName'] ?? sourceSite;
    final String titleAttribute =
        (listingConfig['titleAttribute'] ?? '').toString();

    if (itemSelector.isEmpty || titleSelector.isEmpty) return [];

    final uri = Uri.parse(listingUrl);
    final referer = '${uri.scheme}://${uri.host}/';

    try {
      final response = await http.get(
        uri,
        headers: {'User-Agent': 'Mozilla/5.0'},
      );
      if (response.statusCode != 200) return [];

      final document = html_parser.parse(response.body);
      final items = document.querySelectorAll(itemSelector);

      final results = <ScrapedManga>[];

      for (final item in items) {
        final titleEl = item.querySelector(titleSelector);
        if (titleEl == null) continue;

        final title = (titleAttribute.isNotEmpty
                    ? titleEl.attributes[titleAttribute]
                    : null)
                ?.trim() ??
            titleEl.text.trim();
        final rawSource = titleEl.attributes['href'] ?? '';
        if (title.isEmpty || rawSource.isEmpty) continue;
        final sourceUrl = uri.resolve(rawSource).toString();

        String coverUrl = '';
        if (coverSelector.isNotEmpty) {
          final coverEl = item.querySelector(coverSelector);
          final rawCover = coverEl?.attributes['data-src'] ??
              coverEl?.attributes['src'] ??
              '';
          if (rawCover.isNotEmpty) coverUrl = uri.resolve(rawCover).toString();
        }

        String latestChapter = '';
        String chapterUrl = '';
        if (chapterLinkSelector.isNotEmpty) {
          final chapterEl = item.querySelector(chapterLinkSelector);
          latestChapter = chapterEl?.text.trim() ?? '';
          final rawChapter = chapterEl?.attributes['href'] ?? '';
          if (rawChapter.isNotEmpty) {
            chapterUrl = uri.resolve(rawChapter).toString();
          }
        }

        String description = '';
        if (descriptionSelector.isNotEmpty) {
          final descEl = item.querySelector(descriptionSelector);
          description = descEl?.text.trim() ?? '';
        }

        results.add(ScrapedManga(
          title: title,
          coverUrl: coverUrl,
          sourceUrl: sourceUrl,
          chapterUrl: chapterUrl.isNotEmpty ? chapterUrl : sourceUrl,
          latestChapter: latestChapter,
          description: description,
          sourceSite: sourceSite,
          sourceDisplayName: displayName,
          referer: referer,
        ));
      }

      return results;
    } catch (_) {
      return [];
    }
  }

  static String? _extractBySelector(Document document, Map rule) {
    final List<dynamic> selectors = rule['selectors'] ?? [];
    for (final selector in selectors) {
      final element = document.querySelector(selector as String);
      if (element != null) {
        final text = element.text.trim();
        if (text.isNotEmpty) return text;
      }
    }
    return null;
  }

  static String? _findHrefByLinkText(Document document, String matchText) {
    if (matchText.isEmpty) return null;
    final normalized = matchText.toLowerCase();

    for (final a in document.querySelectorAll('a')) {
      if (a.text.trim().toLowerCase() == normalized) {
        return a.attributes['href'];
      }
    }
    return null;
  }
}