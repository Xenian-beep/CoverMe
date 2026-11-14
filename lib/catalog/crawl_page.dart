import '../models/scraped_manga.dart';

class CrawlPage {
  final List<ScrapedManga> items;
  final int page;

  // 0 when the site doesn't report it.
  final int totalPages;
  final int totalResults;

  const CrawlPage({
    required this.items,
    required this.page,
    this.totalPages = 0,
    this.totalResults = 0,
  });
}