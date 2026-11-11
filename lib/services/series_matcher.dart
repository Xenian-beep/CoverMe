import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import '../models/scraped_manga.dart';
import '../models/series.dart';
import 'update_checker_service.dart' show normalizeChapter;

class _Cand {
  final List<String> titles; 
  final String desc; 
  final String coverUrl;
  final String referer;
  final String chapter;
  final Series? series;
  String? hash;

  _Cand({
    required this.titles,
    required this.desc,
    required this.coverUrl,
    required this.referer,
    required this.chapter,
    this.series,
    this.hash,
  });
}


class LibraryIndex {
  final Map<String, Series> _byUrl = {};
  final Map<String, Series> _byTitle = {};

  LibraryIndex(List<Series> library) {
    for (final s in library) {
      for (final src in s.allSources) {
        _byUrl[src[1]] = s;
      }
      for (final t in SeriesMatcher.normalizedTitles([s.title, ...s.altTitleList])) {
        _byTitle[t] = s;
      }
    }
  }

  Series? find(List<ScrapedManga> sources) {
    for (final s in sources) {
      final byUrl = _byUrl[s.sourceUrl];
      if (byUrl != null) return byUrl;
    }
    for (final s in sources) {
      for (final t in SeriesMatcher.normalizedTitles([s.title, ...s.altTitles])) {
        final hit = _byTitle[t];
        if (hit != null) return hit;
      }
    }
    return null;
  }
}

class SeriesMatcher {
  static final Map<String, String> _hashCache = {};

  // ---------- text helpers ----------

  static String normalizeTitle(String input) {
    var s = input.toLowerCase();
    s = s.replaceAll(RegExp(r"['’‘`]"), '');
    s = s.replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), ' ');
    s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    s = s.replaceFirst(RegExp(r'^(the|a|an) '), '');
    return s;
  }

  static List<String> normalizedTitles(Iterable<String> raw) {
    final out = <String>[];
    for (final r in raw) {
      final n = normalizeTitle(r);
      if (n.length >= 2 && !out.contains(n)) out.add(n);
    }
    return out;
  }

  static String _descKey(String d) {
    final n = normalizeTitle(d.replaceAll(RegExp(r'<[^>]*>'), ' '));
    if (n.length < 40) return '';
    return n.substring(0, n.length < 80 ? n.length : 80);
  }

  static double _dice(String a, String b) {
    final ta = a.split(' ').where((t) => t.isNotEmpty).toSet();
    final tb = b.split(' ').where((t) => t.isNotEmpty).toSet();
    if (ta.isEmpty || tb.isEmpty) return 0;
    return 2 * ta.intersection(tb).length / (ta.length + tb.length);
  }

  static int _lev(String a, String b) {
    var prev = List<int>.generate(b.length + 1, (i) => i);
    for (var i = 1; i <= a.length; i++) {
      final cur = List<int>.filled(b.length + 1, 0);
      cur[0] = i;
      for (var j = 1; j <= b.length; j++) {
        final cost = a[i - 1] == b[j - 1] ? 0 : 1;
        var best = prev[j] + 1;
        if (cur[j - 1] + 1 < best) best = cur[j - 1] + 1;
        if (prev[j - 1] + cost < best) best = prev[j - 1] + cost;
        cur[j] = best;
      }
      prev = cur;
    }
    return prev[b.length];
  }

  static double _sim(String a, String b) {
    if (a.isEmpty || b.isEmpty) return 0;
    if (a == b) return 1;
    final dice = _dice(a, b);
    final maxLen = a.length > b.length ? a.length : b.length;
    final minLen = a.length > b.length ? b.length : a.length;
    if (minLen / maxLen < 0.6) return dice;
    final lev = 1 - _lev(a, b) / maxLen;
    return dice > lev ? dice : lev;
  }

  
  static double _titleScore(_Cand a, _Cand b) {
    if (a.titles.isEmpty || b.titles.isEmpty) return 0;
    final setB = b.titles.toSet();
    for (final t in a.titles) {
      if (setB.contains(t)) return 1.0;
    }
    return _sim(a.titles.first, b.titles.first);
  }

  // ---------- cover fingerprint (difference hash) ----------

  static Future<String?> coverHash(String url, {String referer = ''}) async {
    if (url.isEmpty) return null;
    final cached = _hashCache[url];
    if (cached != null) return cached.isEmpty ? null : cached;

    try {
      final res = await http.get(
        Uri.parse(url),
        headers: {
          'User-Agent': 'Mozilla/5.0',
          if (referer.isNotEmpty) 'Referer': referer,
        },
      ).timeout(const Duration(seconds: 8));

      if (res.statusCode != 200) {
        _hashCache[url] = '';
        return null;
      }
      final decoded = img.decodeImage(res.bodyBytes);
      if (decoded == null) {
        _hashCache[url] = '';
        return null;
      }

      final small = img.copyResize(
        decoded,
        width: 9,
        height: 8,
        interpolation: img.Interpolation.average,
      );

      double lum(img.Pixel p) => 0.299 * p.r + 0.587 * p.g + 0.114 * p.b;

      final sb = StringBuffer();
      for (var y = 0; y < 8; y++) {
        for (var x = 0; x < 8; x++) {
          sb.write(lum(small.getPixel(x, y)) > lum(small.getPixel(x + 1, y)) ? '1' : '0');
        }
      }
      final hash = sb.toString();
      _hashCache[url] = hash;
      return hash;
    } catch (_) {
      _hashCache[url] = '';
      return null;
    }
  }

  static int _hamming(String a, String b) {
    var d = 0;
    final n = a.length < b.length ? a.length : b.length;
    for (var i = 0; i < n; i++) {
      if (a[i] != b[i]) d++;
    }
    return d;
  }

  static Future<String?> _hashOf(_Cand c) async {
    if (c.hash != null && c.hash!.isNotEmpty) return c.hash;
    final h = await coverHash(c.coverUrl, referer: c.referer);
    if (h != null) {
      c.hash = h;
      final s = c.series;
      if (s != null && s.coverHash.isEmpty) {
        try {
          s.coverHash = h;
          await s.save();
        } catch (_) {}
      }
    }
    return h;
  }

  // ---------- candidates ----------

  static String _origin(String url) {
    final u = Uri.tryParse(url);
    if (u == null || u.host.isEmpty) return '';
    return '${u.scheme}://${u.host}/';
  }

  static _Cand _fromScraped(ScrapedManga m) => _Cand(
        titles: normalizedTitles([m.title, ...m.altTitles]),
        desc: _descKey(m.description),
        coverUrl: m.coverUrl,
        referer: m.referer,
        chapter: normalizeChapter(m.latestChapter),
      );

  static _Cand _fromSeries(Series s) => _Cand(
        titles: normalizedTitles([s.title, ...s.altTitleList]),
        desc: '',
        coverUrl: s.coverUrl,
        referer: _origin(s.sourceUrl),
        chapter: normalizeChapter(s.lastKnownChapter),
        series: s,
        hash: s.coverHash.isEmpty ? null : s.coverHash,
      );

  // ---------- the decision ----------

  
  static Future<bool> _isSame(_Cand a, _Cand b) async {
    final t = _titleScore(a, b);
    if (t >= 0.92) return true;

    var points = 0;
    if (t >= 0.75) {
      points += 2;
    } else if (t >= 0.5) {
      points += 1;
    }
    if (a.desc.isNotEmpty && a.desc == b.desc) points += 2;
    if (a.chapter.isNotEmpty && a.chapter == b.chapter) points += 1;
    if (points >= 3) return true;

    
    if (points >= 1) {
      final ha = await _hashOf(a);
      final hb = await _hashOf(b);
      if (ha != null && hb != null) {
        final d = _hamming(ha, hb);
        if (d <= 8) {
          points += 2;
        } else if (d <= 14) {
          points += 1;
        }
      }
    }
    return points >= 3;
  }

  // ---------- public API ----------


  static Future<List<List<ScrapedManga>>> groupDuplicates(
    List<ScrapedManga> items,
  ) async {
    final groups = <List<ScrapedManga>>[];
    final reps = <_Cand>[];

    for (final m in items) {
      final c = _fromScraped(m);
      var placed = false;
      for (var i = 0; i < groups.length; i++) {
        if (await _isSame(c, reps[i])) {
          groups[i].add(m);
          placed = true;
          break;
        }
      }
      if (!placed) {
        groups.add([m]);
        reps.add(c);
      }
    }
    return groups;
  }

  
  static Future<Series?> findInLibrary(
    List<ScrapedManga> sources,
    List<Series> library,
  ) async {
    final fast = LibraryIndex(library).find(sources);
    if (fast != null) return fast;

    final cands = sources.map(_fromScraped).toList();
    for (final s in library) {
      final sc = _fromSeries(s);
      for (final c in cands) {
        if (await _isSame(c, sc)) return s;
      }
    }
    return null;
  }
}