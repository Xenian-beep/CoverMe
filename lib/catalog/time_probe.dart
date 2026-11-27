import 'dart:convert';

import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;

import '../services/scraper_service.dart';
import 'catalog_entry.dart';
import 'release_time.dart';

// For sites whose listings carry no release time: opens the series page and reads when its newest chapter came out, using "series.latestTimeSelector" from the gist ("latestTimeAttribute" when the time sits in an attribute).
class TimeProbe {
  static bool canProbe(String site) {
    final sc = ScraperService.getSiteConfig(site)?['series'];
    return sc is Map && (sc['latestTimeSelector'] ?? '').toString().isNotEmpty;
  }

  // Milliseconds since the epoch, or 0 when the page can't be read or says nothing usable.
  static Future<int> read(CatalogSource src) async {
    final sc = ScraperService.getSiteConfig(src.site)?['series'];
    if (sc is! Map) return 0;
    final selector = (sc['latestTimeSelector'] ?? '').toString();
    final attribute = (sc['latestTimeAttribute'] ?? '').toString();
    final uri = Uri.tryParse(src.url);
    if (selector.isEmpty || uri == null || uri.host.isEmpty) return 0;

    try {
      final res = await http.get(uri, headers: {
        'User-Agent': 'Mozilla/5.0',
        'Referer': '${uri.scheme}://${uri.host}/',
      }).timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) return 0;

      final doc =
          html_parser.parse(utf8.decode(res.bodyBytes, allowMalformed: true));
      final el = doc.querySelector(selector);
      final raw = attribute.isNotEmpty ? el?.attributes[attribute] : el?.text;
      return ReleaseTime.parse(raw ?? '');
    } catch (_) {
      return 0;
    }
  }
}