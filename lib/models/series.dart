import 'package:hive/hive.dart';

part 'series.g.dart';

@HiveType(typeId: 0)
class Series extends HiveObject {
  @HiveField(0)
  String title;

  @HiveField(1)
  String coverUrl;

  @HiveField(2)
  String sourceUrl;

  @HiveField(3)
  String category;

  @HiveField(4)
  bool isFavourite;

  @HiveField(5)
  bool isFollowing;

  @HiveField(6)
  String lastKnownChapter;

  @HiveField(7)
  DateTime addedDate;

  @HiveField(8, defaultValue: '')
  String lastReadChapter;

  @HiveField(9, defaultValue: '')
  String sourceSite;

  
  @HiveField(10, defaultValue: '')
  String altTitles;

  
  @HiveField(11, defaultValue: '')
  String coverHash;

  
  @HiveField(12, defaultValue: '')
  String mirrors;

  @HiveField(13, defaultValue: '')
  String description;

  // When I last opened a chapter or marked one read (ms since the epoch); 0 = never. Orders "Continue reading" on Home.
  @HiveField(14, defaultValue: 0)
  int lastReadAt;

  Series({
    required this.title,
    required this.coverUrl,
    required this.sourceUrl,
    required this.category,
    this.isFavourite = false,
    this.isFollowing = false,
    this.lastKnownChapter = '',
    this.lastReadChapter = '',
    this.sourceSite = '',
    this.altTitles = '',
    this.coverHash = '',
    this.mirrors = '',
    this.description = '',
    this.lastReadAt = 0,
    DateTime? addedDate,
  }) : addedDate = addedDate ?? DateTime.now();

  bool get hasProgress => lastReadChapter.isNotEmpty;

  bool get hasUpdate =>
      lastKnownChapter.isNotEmpty && lastKnownChapter != lastReadChapter;

  List<String> get altTitleList =>
      altTitles.isEmpty ? [] : altTitles.split('\n');

  
  List<List<String>> get allSources {
    final out = <List<String>>[
      [sourceSite, sourceUrl],
    ];
    for (final line in mirrors.split('\n')) {
      final i = line.indexOf('|');
      if (i < 0) continue;
      out.add([line.substring(0, i), line.substring(i + 1)]);
    }
    return out;
  }

  bool hasSourceUrl(String url) => allSources.any((s) => s[1] == url);

  void addMirror(String site, String url) {
    if (hasSourceUrl(url)) return;
    mirrors = mirrors.isEmpty ? '$site|$url' : '$mirrors\n$site|$url';
  }
}