class ScrapedManga {
  final String title;
  final String coverUrl;
  final String sourceUrl;
  final String chapterUrl;
  final String latestChapter;
  final String description;
  final String sourceSite;
  final String sourceDisplayName;
  final List<String> altTitles;
  final List<String> genres;
  final String status; 
  final String type; 
  final String referer; 

  const ScrapedManga({
    required this.title,
    required this.coverUrl,
    required this.sourceUrl,
    required this.chapterUrl,
    required this.latestChapter,
    required this.description,
    required this.sourceSite,
    required this.sourceDisplayName,
    this.altTitles = const [],
    this.genres = const [],
    this.status = '',
    this.type = '',
    this.referer = '',
  });
}


class DiscoverEntry {
  final List<ScrapedManga> sources; 

  const DiscoverEntry(this.sources);

  ScrapedManga get primary => sources.first;
  String get title => primary.title;

  ScrapedManga get coverSource => sources.firstWhere(
        (s) => s.coverUrl.isNotEmpty,
        orElse: () => primary,
      );

  String get description {
    var best = '';
    for (final s in sources) {
      if (s.description.length > best.length) best = s.description;
    }
    return best.replaceAll(RegExp(r'<[^>]*>'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  List<String> get genres {
    final out = <String>[];
    for (final s in sources) {
      for (final g in s.genres) {
        if (!out.contains(g)) out.add(g);
      }
    }
    return out;
  }

  String get status =>
      sources.map((s) => s.status).firstWhere((v) => v.isNotEmpty, orElse: () => '');

  String get type =>
      sources.map((s) => s.type).firstWhere((v) => v.isNotEmpty, orElse: () => '');

  
  List<String> get allTitles {
    final out = <String>[title];
    for (final s in sources) {
      for (final t in [s.title, ...s.altTitles]) {
        if (t.isNotEmpty && !out.contains(t)) out.add(t);
      }
    }
    return out;
  }
}