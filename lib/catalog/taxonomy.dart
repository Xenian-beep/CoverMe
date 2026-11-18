import 'dart:convert';

import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;

// Result of sorting a site's raw labels into the app's own vocabulary.
class Classified {
  final Set<String> genres; // canonical genre keys
  final Set<String> tags; // cleaned free-form labels that are not genres
  final String type; // '' | manga | manhwa | manhua

  const Classified(this.genres, this.tags, this.type);
}

// The app's own vocabulary. Every site's wording is mapped onto this before anything is stored or filtered, so "Slice-of-Life", "slice of life" and MangaDex's tag all end up as the same genre.
class Taxonomy {
  Taxonomy._();

  // Its own gist, separate from the scraper rules. No commit hash in the link, so edits go live. Optional: the app uses the built-in defaults below if this can't be loaded.
  static const String url =
      'https://gist.githubusercontent.com/Xenian-beep/1dd6d0b6a99219d7a8e6f68b92f9bcfe/raw/taxonomy.json';
  static const String _cacheKey = 'cachedTaxonomy';

  // Canonical genres: normalised key -> display label.
  static const Map<String, String> genreLabels = {
    'action': 'Action',
    'adventure': 'Adventure',
    'boys love': "Boys' Love",
    'comedy': 'Comedy',
    'cooking': 'Cooking',
    'crime': 'Crime',
    'drama': 'Drama',
    'ecchi': 'Ecchi',
    'fantasy': 'Fantasy',
    'gender bender': 'Gender Bender',
    'girls love': "Girls' Love",
    'harem': 'Harem',
    'historical': 'Historical',
    'horror': 'Horror',
    'isekai': 'Isekai',
    'josei': 'Josei',
    'magic': 'Magic',
    'martial arts': 'Martial Arts',
    'mature': 'Mature',
    'mecha': 'Mecha',
    'medical': 'Medical',
    'military': 'Military',
    'mystery': 'Mystery',
    'psychological': 'Psychological',
    'romance': 'Romance',
    'school life': 'School Life',
    'sci fi': 'Sci-Fi',
    'seinen': 'Seinen',
    'shoujo': 'Shoujo',
    'shounen': 'Shounen',
    'slice of life': 'Slice of Life',
    'sports': 'Sports',
    'supernatural': 'Supernatural',
    'thriller': 'Thriller',
    'tragedy': 'Tragedy',
  };

  static const Set<String> typeWords = {'manga', 'manhwa', 'manhua'};

  static const Map<String, String> _defaultGenreAliases = {
    'acton': 'action',
    'adenture': 'adventure',
    'einen': 'seinen',
    'shonen': 'shounen',
    'shojo': 'shoujo',
    'scifi': 'sci fi',
    'science fiction': 'sci fi',
    'martial art': 'martial arts',
    'wuxia': 'martial arts',
    'xianxia': 'fantasy',
    'school': 'school life',
    'sport': 'sports',
    'genderbender': 'gender bender',
    'yaoi': 'boys love',
    'bl': 'boys love',
    'shounen ai': 'boys love',
    'shonen ai': 'boys love',
    'yuri': 'girls love',
    'gl': 'girls love',
    'shoujo ai': 'girls love',
    'shojo ai': 'girls love',
    'adult': 'mature',
    'psychology': 'psychological',
    'mysteries': 'mystery',
  };

  static const Set<String> _defaultNoise = {
    'updating',
    'unknown',
    'n a',
    'na',
    'ladies',
    'other',
    'others',
    'comic',
    'comics',
  };

  static Map<String, String> _genreAliases = {..._defaultGenreAliases};
  static Set<String> _noise = {..._defaultNoise};

  // Lowercase, strip punctuation and apostrophes, collapse spaces. "Sci-Fi" -> "sci fi", "Boys' Love" -> "boys love".
  static String key(String raw) {
    var s = raw.toLowerCase();
    s = s.replaceAll(RegExp(r"['’‘`]"), '');
    s = s.replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), ' ');
    return s.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  // Canonical genre key for a raw label, or null if it isn't a genre.
  static String? genreKey(String raw) {
    final k = key(raw);
    if (k.isEmpty) return null;
    if (genreLabels.containsKey(k)) return k;
    return _genreAliases[k];
  }

  static String genreLabel(String genreKey) =>
      genreLabels[genreKey] ?? genreKey;

  // Sorts raw labels into genres, free-form tags and a type hint.
  static Classified classify(Iterable<String> raw) {
    final genres = <String>{};
    final tags = <String>{};
    var type = '';

    for (final r in raw) {
      final k = key(r);
      if (k.isEmpty || k.length > 40 || _noise.contains(k)) continue;

      if (typeWords.contains(k)) {
        if (type.isEmpty) type = k;
        continue;
      }

      final g = genreKey(r);
      if (g != null) {
        genres.add(g);
        continue;
      }

      tags.add(_cleanTag(k));
    }
    return Classified(genres, tags, type);
  }

  static String _cleanTag(String k) {
    // "cheat systems" -> "cheat system" so near-duplicates collapse.
    if (k.length > 4 && k.endsWith('s') && !k.endsWith('ss')) {
      return k.substring(0, k.length - 1);
    }
    return k;
  }

  // ongoing | completed | hiatus | cancelled | '' (unknown)
  static String status(String raw) {
    final k = key(raw);
    if (k.isEmpty) return '';
    if (k.contains('ongoing') ||
        k.contains('releasing') ||
        k.contains('publishing') ||
        k.contains('in progress')) {
      return 'ongoing';
    }
    if (k.contains('complete') || k.contains('finished') || k == 'ended') {
      return 'completed';
    }
    if (k.contains('hiatus') || k.contains('on hold') || k.contains('paused')) {
      return 'hiatus';
    }
    if (k.contains('cancel') ||
        k.contains('discontinued') ||
        k.contains('dropped')) {
      return 'cancelled';
    }
    return '';
  }

  // AniList countryOfOrigin: JP / KR / CN / TW.
  static String typeFromCountry(String? code) {
    switch ((code ?? '').toUpperCase()) {
      case 'JP':
        return 'manga';
      case 'KR':
        return 'manhwa';
      case 'CN':
      case 'TW':
      case 'HK':
        return 'manhua';
      default:
        return '';
    }
  }

  // MangaDex originalLanguage: ja / ko / zh / zh-hk ...
  static String typeFromLanguage(String? lang) {
    final l = (lang ?? '').toLowerCase();
    if (l == 'ja') return 'manga';
    if (l == 'ko') return 'manhwa';
    if (l.startsWith('zh')) return 'manhua';
    return '';
  }

  // Fetches taxonomy.json from the gist and layers it over the defaults. Falls back to the last cached copy, then to the built-in defaults.
  static Future<void> loadOverrides() async {
    String? body;
    try {
      final res = await http
          .get(Uri.parse(url))
          .timeout(const Duration(seconds: 8));
      if (res.statusCode == 200) {
        body = res.body;
        if (Hive.isBoxOpen('configBox')) {
          await Hive.box('configBox').put(_cacheKey, body);
        }
      }
    } catch (_) {
      // offline or file not created yet: use cache/defaults
    }

    if (body == null && Hive.isBoxOpen('configBox')) {
      final cached = Hive.box('configBox').get(_cacheKey);
      if (cached is String) body = cached;
    }
    if (body == null) return;

    try {
      final j = jsonDecode(body);
      if (j is! Map) return;

      final aliases = {..._defaultGenreAliases};
      final rawAliases = j['genreAliases'];
      if (rawAliases is Map) {
        rawAliases.forEach((a, c) {
          final alias = key(a.toString());
          final canon = key(c.toString());
          if (alias.isNotEmpty && genreLabels.containsKey(canon)) {
            aliases[alias] = canon;
          }
        });
      }
      _genreAliases = aliases;

      final noise = {..._defaultNoise};
      final rawNoise = j['noise'];
      if (rawNoise is List) {
        for (final n in rawNoise) {
          final k = key(n.toString());
          if (k.isNotEmpty) noise.add(k);
        }
      }
      _noise = noise;
    } catch (_) {
      // bad JSON in the gist: keep whatever was active
    }
  }
}