
import 'package:http/http.dart' as http;
import 'package:html/parser.dart' as html_parser;
import 'package:html/dom.dart';

import '../models/discover_query.dart';
import '../models/scraped_manga.dart';
import 'mangadex_service.dart';
import 'scraper_config_service.dart';
import 'series_detail_service.dart';

class ScraperService {
  static Map<String, dynamic>? _rulesCache;

  static Future<void> initRules() async {
    _rulesCache ??= await ScraperConfigService.loadRules();
  }

  static List<String> get supportedSites =>
      _rulesCache?.keys.toList() ?? [];

  static Map<String, dynamic>? getSiteConfig(String site) {
    final rule = _rulesCache?[site];
    return rule == null ? null : Map<String, dynamic>.from(rule);
  }

  static String siteType(String site) =>
      (_rulesCache?[site]?['type'] ?? 'html').toString();

  static List<String> siteLanguages(String site) {
    final languages = _rulesCache?[site]?['languages'];
    return languages is List
        ? languages.map((e) => e.toString()).toList()
        : ['en'];
  }

  static Map<String, String> coverHeaders(String site) {
    final cfg = _rulesCache?[site];

    if (cfg == null || cfg['type'] == 'mangadex') {
      return const {};
    }

    final base =
        (cfg['imageReferer'] ?? cfg['defaultListingUrl'])?.toString();

    final uri = base == null ? null : Uri.tryParse(base);

    if (uri == null || uri.host.isEmpty) {
      return const {};
    }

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

    // "chapters": the newest chapter is the highest number in the site's chapter list (the same list the detail screen shows). For sites whose series page doesn't carry the list itself.
    if (rule['mode'] == 'chapters') {
      try {
        final groups = await SeriesDetailService.fetchChapters(
          [(site: sourceSite, url: url)],
        );
        for (final g in groups) {
          if (g.value != null) return g.number; // sorted newest first
        }
      } catch (_) {}
      return null;
    }

    try {
      final response = await http
          .get(
            Uri.parse(url),
            headers: {'User-Agent': 'Mozilla/5.0'},
          )
          .timeout(const Duration(seconds: 15));

      if (response.statusCode != 200) return null;

      final document = html_parser.parse(response.body);
      final String mode = (rule['mode'] ?? 'cssSelector').toString();

      if (mode == 'linkText') {
        final matchText = (rule['matchText'] ?? '').toString();
        final pattern =
            (rule['hrefPattern'] ?? r'chapter-([\w\-\.]+)').toString();

        final href = _findHrefByLinkText(document, matchText);
        if (href == null) return null;

        final match = RegExp(pattern).firstMatch(href);

        return match != null && match.groupCount >= 1
            ? match.group(1)
            : null;
      } else if (mode == 'cssHref') {
        final pattern = RegExp(
          (rule['hrefPattern'] ?? r'chapter-([\w\-\.]+)').toString(),
        );

        final List<dynamic> selectors = rule['selectors'] is List
            ? rule['selectors']
            : [];

        final pickMax = rule['pick'] == 'max';

        String? best;
        double? bestValue;

        for (final selector in selectors) {
          for (final el
              in document.querySelectorAll(selector.toString())) {
            final href = el.attributes['href'];
            if (href == null) continue;

            final match = pattern.firstMatch(href);
            if (match == null || match.groupCount < 1) continue;

            final found = match.group(1)!;

            if (!pickMax) return found;

            final value = double.tryParse(
              found.replaceAll('-', '.'),
            );

            if (value != null &&
                (bestValue == null || value > bestValue)) {
              best = found;
              bestValue = value;
            }
          }
        }

        return best;
      } else {
        return _extractBySelector(document, rule);
      }
    } catch (_) {
      return null;
    }
  }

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

    final selector =
        (rule['firstChapterSelector'] ?? '').toString();

    final matchText =
        (rule['firstChapterMatchText'] ?? '').toString();

    if (selector.isEmpty && matchText.isEmpty) return null;

    try {
      final response = await http
          .get(
            Uri.parse(seriesUrl),
            headers: {'User-Agent': 'Mozilla/5.0'},
          )
          .timeout(const Duration(seconds: 15));

      if (response.statusCode != 200) return null;

      final document = html_parser.parse(response.body);

      if (selector.isNotEmpty) {
        final href =
            document.querySelector(selector)?.attributes['href'];

        if (href != null && href.isNotEmpty) {
          return Uri.parse(seriesUrl).resolve(href).toString();
        }
      }

      if (matchText.isEmpty) return null;

      final href = _findHrefByLinkText(document, matchText);

      return href == null
          ? null
          : Uri.parse(seriesUrl).resolve(href).toString();
    } catch (_) {
      return null;
    }
  }

  static String buildChapterUrl({
    required String seriesUrl,
    required String chapterInput,
  }) {
    final base = seriesUrl.endsWith('/')
        ? seriesUrl.substring(0, seriesUrl.length - 1)
        : seriesUrl;

    return '$base/chapter-$chapterInput';
  }

  static String? listingUrlFor(String site, DiscoverQuery q) {
    final config = getSiteConfig(site);
    if (config == null) return null;

    if (q.types.isNotEmpty ||
        q.statuses.isNotEmpty ||
        q.genres.length > 1) {
      return null;
    }

    if (q.genres.isEmpty) {
      return config['defaultListingUrl'] as String?;
    }

    final slug =
        q.genres.first.toLowerCase().replaceAll(' ', '-');

    final known = (config['genres'] is List)
        ? (config['genres'] as List)
            .map((e) => e.toString())
            .toList()
        : <String>[];

    if (!known.contains(slug)) return null;

    final template = config['genreUrlTemplate'];

    return template is String
        ? template.replaceAll('{genre}', slug)
        : null;
  }

  static Future<List<ScrapedManga>> fetchListing({
    required String listingUrl,
    required String sourceSite,
  }) async {
    _rulesCache ??= await ScraperConfigService.loadRules();

    final rule = _rulesCache?[sourceSite];
    final listingConfig = rule?['listing'];

    if (listingConfig is! Map) return [];

    final String itemSelector =
        (listingConfig['itemSelector'] ?? '').toString();

    final String titleSelector =
        (listingConfig['titleSelector'] ?? '').toString();

    final String coverSelector =
        (listingConfig['coverSelector'] ?? '').toString();

    final String chapterLinkSelector =
        (listingConfig['chapterLinkSelector'] ?? '').toString();

    final String descriptionSelector =
        (listingConfig['descriptionSelector'] ?? '').toString();

    final String displayName =
        (rule?['displayName'] ?? sourceSite).toString();

    final String titleAttribute =
        (listingConfig['titleAttribute'] ?? '').toString();

    if (itemSelector.isEmpty || titleSelector.isEmpty) {
      return [];
    }

    final uri = Uri.parse(listingUrl);
    final referer = '${uri.scheme}://${uri.host}/';

    try {
      final response = await http
          .get(
            uri,
            headers: {'User-Agent': 'Mozilla/5.0'},
          )
          .timeout(const Duration(seconds: 15));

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

          if (rawCover.isNotEmpty) {
            coverUrl = uri.resolve(rawCover).toString();
          }
        }

        String latestChapter = '';
        String chapterUrl = '';

        if (chapterLinkSelector.isNotEmpty) {
          final chapterEl =
              item.querySelector(chapterLinkSelector);

          latestChapter = chapterEl?.text.trim() ?? '';

          final rawChapter =
              chapterEl?.attributes['href'] ?? '';

          if (rawChapter.isNotEmpty) {
            chapterUrl = uri.resolve(rawChapter).toString();
          }
        }

        String description = '';

        if (descriptionSelector.isNotEmpty) {
          final descEl =
              item.querySelector(descriptionSelector);

          description = descEl?.text.trim() ?? '';
        }

        results.add(
          ScrapedManga(
            title: title,
            coverUrl: coverUrl,
            sourceUrl: sourceUrl,
            chapterUrl:
                chapterUrl.isNotEmpty ? chapterUrl : sourceUrl,
            latestChapter: latestChapter,
            description: description,
            sourceSite: sourceSite,
            sourceDisplayName: displayName,
            referer: referer,
          ),
        );
      }

      return results;
    } catch (_) {
      return [];
    }
  }

  static String? _extractBySelector(
    Document document,
    Map rule,
  ) {
    final List<dynamic> selectors = rule['selectors'] is List
        ? rule['selectors']
        : [];

    for (final selector in selectors) {
      final element =
          document.querySelector(selector.toString());

      if (element != null) {
        final text = element.text.trim();

        if (text.isNotEmpty) return text;
      }
    }

    return null;
  }

  static String? _findHrefByLinkText(
    Document document,
    String matchText,
  ) {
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
