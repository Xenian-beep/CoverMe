import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:hive/hive.dart';

class ScraperConfigService {
  static const String configUrl =
      'https://gist.githubusercontent.com/Xenian-beep/6845cd754318d18ee5351926dc604645/raw/scraper_rules.json';

  static const String _cacheKey = 'cachedRules';

  /// The background isolate sets this to false so it never writes to a box
  /// the main isolate has open.
  static bool writeCache = true;

  static Future<Map<String, dynamic>> loadRules() async {
    final box = Hive.box('configBox');

    try {
      final response = await http
          .get(Uri.parse(configUrl))
          .timeout(const Duration(seconds: 8));

      if (response.statusCode == 200) {
        final Map<String, dynamic> parsed = jsonDecode(response.body);
        if (writeCache) await box.put(_cacheKey, response.body);
        return parsed;
      }
    } catch (_) {
      // network error, timeout, bad JSON — fall through to cache
    }

    final cached = box.get(_cacheKey);
    if (cached != null) {
      try {
        return jsonDecode(cached as String);
      } catch (_) {
        return {};
      }
    }

    return {};
  }
}