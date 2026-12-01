import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher_string.dart';

import '../catalog/catalog_entry.dart';
import '../catalog/catalog_grower.dart';
import '../catalog/catalog_store.dart';
import '../catalog/taxonomy.dart';
import '../models/scraped_manga.dart';
import '../models/series.dart';
import '../services/library_service.dart';
import '../services/scraper_service.dart';
import '../services/series_matcher.dart';
import '../services/services_repository.dart';
import '../services/update_checker_service.dart';
import '../widgets/cover_image.dart';
import '../widgets/star_rating.dart';
import 'series_detail_screen.dart';

const _pageSize = 20;
const _typeOptions = ['manga', 'manhwa', 'manhua'];
const _statusOptions = ['ongoing', 'completed', 'hiatus'];
const _starOptions = [0.0, 3.0, 3.5, 4.0, 4.5];
const _sortLabels = {
  CatalogSort.recent: 'Latest releases',
  CatalogSort.title: 'Title A–Z',
  CatalogSort.sources: 'Most sources',
  CatalogSort.added: 'Newly added',
  CatalogSort.rating: 'Top rated',
};

String _titleCase(String s) => s
    .split(' ')
    .map((w) => w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1)}')
    .join(' ');

String _siteName(String site) =>
    (ScraperService.getSiteConfig(site)?['displayName'] ?? site).toString();

// Bridges a catalogue entry to the model the (detail screen and library service) already understand. Sites with their own reader come first.
DiscoverEntry _toDiscover(CatalogEntry e) {
  final own = <CatalogSource>[];
  final dex = <CatalogSource>[];
  for (final s in e.sources) {
    if (s.url.isEmpty) continue;
    (ScraperService.siteType(s.site) == 'mangadex' ? dex : own).add(s);
  }
  final genres = e.genres.map(Taxonomy.genreLabel).toList();

  return DiscoverEntry([
    for (final s in [...own, ...dex])
      ScrapedManga(
        title: e.title,
        coverUrl: s.coverUrl.isNotEmpty
            ? s.coverUrl
            : (s.site == e.coverSite ? e.coverUrl : ''),
        sourceUrl: s.url,
        chapterUrl: s.url,
        latestChapter: s.latestChapter,
        description: e.description,
        sourceSite: s.site,
        sourceDisplayName: _siteName(s.site),
        altTitles: e.altTitles,
        genres: genres,
        status: e.status,
        type: e.type,
        referer: ScraperService.coverHeaders(s.site)['Referer'] ?? '',
        rating: s.rating,
        ratingCount: s.ratingCount,
      ),
  ]);
}

class DiscoverScreen extends StatefulWidget {
  const DiscoverScreen({super.key});

  @override
  State<DiscoverScreen> createState() => _DiscoverScreenState();
}

class _DiscoverScreenState extends State<DiscoverScreen> {
  final _repo = SeriesRepository();
  final _store = CatalogStore.instance;
  final _searchController = TextEditingController();
  final _scroll = ScrollController();

  CatalogQuery _query = const CatalogQuery();
  List<String> _ids = const []; // snapshot of the current search
  int _page = 1;
  final Map<String, int> _pageBySearch = {};

  Timer? _debounce;
  bool _initialised = false; // the first page has been built
  bool _navigated = false; // I searched, filtered, changed page or scrolled
  int _topSeen = 0; // topUpdates value when the list on screen was built
  LibraryIndex? _libIndex; // rebuilt only when the library changes

  final Set<String> _fetchingRead = {};
  final Set<String> _adding = {};

  @override
  void initState() {
    super.initState();
    UpdateCheckerService.libraryChanged.addListener(_onLibraryChanged);
    _store.topUpdates.addListener(_onTopUpdates);
    CatalogGrower.instance.latestReady.addListener(_onLatestReady);
    _scroll.addListener(() {
      if (_scroll.hasClients && _scroll.offset > 80) _navigated = true;
    });
    _init();
  }

  @override
  void dispose() {
    UpdateCheckerService.libraryChanged.removeListener(_onLibraryChanged);
    _store.topUpdates.removeListener(_onTopUpdates);
    CatalogGrower.instance.latestReady.removeListener(_onLatestReady);
    _debounce?.cancel();
    _searchController.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onLibraryChanged() {
    _libIndex = null;
    if (mounted) setState(() {});
  }

  // The newest pages of every site are in. This is the one time the first page builds itself: if I haven't touched anything yet, it is replaced by the latest releases. After that it only changes when I refresh.
  void _onLatestReady() {
    if (!mounted || !CatalogGrower.instance.latestReady.value) return;
    if (_initialised && !_navigated) {
      _rebuild(page: 1);
    } else {
      setState(() {});
    }
  }

  // New releases reached the top of the lists in the background. The list on screen stays exactly as it is; only when nothing is shown yet does it fill in by itself.
  void _onTopUpdates() {
    if (!mounted) return;
    if (_ids.isEmpty) {
      _rebuild(page: 1);
    } else {
      setState(() {});
    }
  }

  // Runs the current search again on what the catalogue knows now and shows [page] of it. This is where the list on screen changes order, so a series that got a new chapter moves to its new place.
  void _rebuild({required int page}) {
    final ids = _store.query(_query);
    setState(() {
      _ids = ids;
      _page = page.clamp(1, _pageCount).toInt();
      _topSeen = _store.topUpdates.value;
    });
    _pageBySearch[_query.signature] = _page;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    CatalogGrower.instance.setVisible(_pageIds());
  }

  // Refresh: read the newest pages again, then show the list from page 1.
  Future<void> _refresh() async {
    await CatalogGrower.instance.refreshNow();
    if (mounted) _rebuild(page: 1);
  }

  // Opens on page 1 of the latest releases, like a fresh visit: no search, no filters, and not the page I was on last time. What is already in the catalogue shows at once; when the newest pages of every site have been read, page 1 is rebuilt from them (see [_onLatestReady]).
  Future<void> _init() async {
    await _store.init();
    if (!mounted) return;
    _applyQuery(const CatalogQuery(), page: 1);
    _initialised = true;
    CatalogGrower.instance.start();
  }

  // ---------- searching and paging ----------

  int get _pageCount =>
      _ids.isEmpty ? 1 : ((_ids.length + _pageSize - 1) ~/ _pageSize);

  // Going back to a search I left/ returns to the page I was on
  void _applyQuery(CatalogQuery q, {int? page}) {
    _pageBySearch[_query.signature] = _page;
    final ids = _store.query(q);
    final remembered = page ?? _pageBySearch[q.signature] ?? 1;
    setState(() {
      _query = q;
      _ids = ids;
      _page = remembered.clamp(1, _pageCount).toInt();
      _topSeen = _store.topUpdates.value;
    });
    if (_initialised) _navigated = true;
    CatalogGrower.instance.setVisible(_pageIds());
  }

  // Pages stay exactly as they were first loaded, so going back and forth never shows a series twice or skips one; the list only gets re-sorted on refresh. Reaching the last page adds what the catalogue has learned since (the older series the background crawl found), at the end only, so there is a next page to go to.
  void _goToPage(int p) {
    _navigated = true;
    if (p >= _pageCount) _extendSnapshot();
    setState(() => _page = p.clamp(1, _pageCount).toInt());
    _pageBySearch[_query.signature] = _page;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    CatalogGrower.instance.setVisible(_pageIds());
  }

  // Appends series that are new to the list and sort after its last one. Series that would land higher up (newly released ones) wait for a refresh. Only the latest-releases order grows this way; other sorts keep their list until the search changes.
  void _extendSnapshot() {
    if (_query.sort != CatalogSort.recent || _ids.isEmpty) return;
    final fresh = _store.query(_query);
    final known = _ids.toSet();
    final from = fresh.indexOf(_ids.last);
    final added = [
      for (var i = from < 0 ? 0 : from + 1; i < fresh.length; i++)
        if (!known.contains(fresh[i])) fresh[i],
    ];
    if (added.isNotEmpty) _ids = [..._ids, ...added];
  }

  List<CatalogEntry> get _pageItems =>
      _store.pageOf(_ids, _page, size: _pageSize).items;

  void _onSearchChanged(String text) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      _applyQuery(_query.copyWith(text: text.trim()), page: 1);
    });
  }

  Future<void> _openFilters() async {
    final result = await showModalBottomSheet<CatalogQuery>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _FilterSheet(initial: _query),
    );
    if (result != null) _applyQuery(result, page: 1);
  }

  Future<void> _jumpDialog() async {
    final controller = TextEditingController(text: '$_page');
    final result = await showDialog<int>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Go to page'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(hintText: '1 – $_pageCount'),
          onSubmitted: (v) => Navigator.pop(context, int.tryParse(v)),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(
            onPressed: () =>
                Navigator.pop(context, int.tryParse(controller.text.trim())),
            child: const Text('Go'),
          ),
        ],
      ),
    );
    if (result != null) _goToPage(result);
  }

  // ---------- catalogue upkeep ----------

  List<String> _pageIds() => _pageItems.map((e) => e.id).toList();

  // ---------- actions ----------

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openUrl(String url) async {
    if (await canLaunchUrlString(url)) {
      await launchUrlString(url, mode: LaunchMode.externalApplication);
    } else {
      _toast('Could not open that link');
    }
  }

  Future<void> _openDetail(DiscoverEntry e, Series? matched) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SeriesDetailScreen(series: matched, entry: e),
      ),
    );
    if (mounted) {
      _libIndex = null;
      setState(() {});
    }
  }

  Future<void> _read(
      DiscoverEntry e, ScrapedManga source, Series? matched) async {
    if (matched != null) {
      final url = matched.hasUpdate && source.chapterUrl.isNotEmpty
          ? source.chapterUrl
          : source.sourceUrl;
      await _openUrl(url);
      return;
    }

    // Not in the library yet: start at chapter 1.
    final key = e.primary.sourceUrl;
    setState(() => _fetchingRead.add(key));
    final first = await ScraperService.fetchFirstChapterUrl(
      seriesUrl: source.sourceUrl,
      sourceSite: source.sourceSite,
    );
    if (mounted) setState(() => _fetchingRead.remove(key));

    if (first != null) {
      await _openUrl(first);
    } else {
      _toast('Could not find chapter 1 — opening the series page instead');
      await _openUrl(source.sourceUrl);
    }
  }

  Future<void> _showJumpToChapterDialog(ScrapedManga manga) async {
    final controller = TextEditingController();

    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Jump to chapter'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: controller,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Chapter number',
                hintText: 'e.g. 42, or 3-2 for decimal chapters',
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'This builds the link directly — it isn\'t checked against the site, so it may not exist.',
              style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('Open'),
          ),
        ],
      ),
    );

    if (result != null && result.isNotEmpty) {
      await _openUrl(ScraperService.buildChapterUrl(
        seriesUrl: manga.sourceUrl,
        chapterInput: result,
      ));
    }
  }

  Future<void> _add(DiscoverEntry e) async {
    final key = e.primary.sourceUrl;
    if (_adding.contains(key)) return;
    setState(() => _adding.add(key));

    try {
      final result = await LibraryService.addEntry(e);
      _toast(result.linked
          ? 'Already in your library — linked this source to “${result.series.title}”'
          : '${e.title} added to library');
    } finally {
      _libIndex = null;
      if (mounted) setState(() => _adding.remove(key));
    }
  }

  // ---------- UI ----------

  String _sourceLabel(DiscoverEntry e, ScrapedManga s) {
    final sameSite =
        e.sources.where((x) => x.sourceSite == s.sourceSite).length > 1;
    return sameSite ? '${s.sourceDisplayName} — ${s.title}' : s.sourceDisplayName;
  }

  Widget _smallChip(String label) => Chip(
        label: Text(label, style: const TextStyle(fontSize: 10)),
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      );

  int get _activeCount =>
      _query.genres.length +
      _query.excludeGenres.length +
      _query.types.length +
      _query.statuses.length +
      (_query.minStars > 0 ? 1 : 0);

  Widget _buildActiveFilters() {
    final scheme = Theme.of(context).colorScheme;
    Widget chip(String label, VoidCallback onDelete, {bool exclude = false}) =>
        InputChip(
          label: Text(label),
          avatar: exclude ? const Icon(Icons.block, size: 16) : null,
          backgroundColor: exclude ? scheme.errorContainer : null,
          visualDensity: VisualDensity.compact,
          onDeleted: onDelete,
        );

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Wrap(
          spacing: 6,
          runSpacing: 0,
          children: [
            for (final g in _query.genres)
              chip(
                Taxonomy.genreLabel(g),
                () => _applyQuery(
                    _query.copyWith(genres: {..._query.genres}..remove(g)),
                    page: 1),
              ),
            for (final g in _query.excludeGenres)
              chip(
                Taxonomy.genreLabel(g),
                () => _applyQuery(
                    _query.copyWith(
                        excludeGenres: {..._query.excludeGenres}..remove(g)),
                    page: 1),
                exclude: true,
              ),
            for (final t in _query.types)
              chip(
                _titleCase(t),
                () => _applyQuery(
                    _query.copyWith(types: {..._query.types}..remove(t)),
                    page: 1),
              ),
            for (final s in _query.statuses)
              chip(
                _titleCase(s),
                () => _applyQuery(
                    _query.copyWith(statuses: {..._query.statuses}..remove(s)),
                    page: 1),
              ),
            if (_query.minStars > 0)
              chip(
                '${_query.minStars}★ and up',
                () => _applyQuery(_query.copyWith(minStars: 0), page: 1),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildCard(CatalogEntry entry, Series? matched, DiscoverEntry e) {
    final p = e.primary;
    final cover = e.coverSource;
    final isFetching = _fetchingRead.contains(p.sourceUrl);
    final isAdding = _adding.contains(p.sourceUrl);
    final hasNew = matched?.hasUpdate ?? false;
    final description = e.description;

    final siteNames = <String>[];
    for (final s in e.sources) {
      if (!siteNames.contains(s.sourceDisplayName)) {
        siteNames.add(s.sourceDisplayName);
      }
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openDetail(e, matched),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CoverImage(
                url: cover.coverUrl,
                sourceSite: cover.sourceSite,
                width: 64,
                height: 90,
                radius: 6,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            e.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                        if (hasNew)
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 5, vertical: 2),
                            decoration: BoxDecoration(
                              color: Theme.of(context).colorScheme.error,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: const Text(
                              'NEW',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 9,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (entry.rating > 0) ...[
                      const SizedBox(height: 2),
                      StarRating(
                        rating: entry.rating,
                        sources: entry.ratedSourceCount,
                      ),
                    ],
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      children: [
                        for (final n in siteNames) _smallChip(n),
                        if (entry.type.isNotEmpty)
                          _smallChip(_titleCase(entry.type)),
                        if (entry.status.isNotEmpty)
                          _smallChip(_titleCase(entry.status)),
                        for (final g in entry.genres.take(3))
                          _smallChip(Taxonomy.genreLabel(g)),
                      ],
                    ),
                    if (description.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        description,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style:
                            TextStyle(fontSize: 12, color: Colors.grey.shade600),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        OutlinedButton.icon(
                          onPressed:
                              isFetching ? null : () => _read(e, p, matched),
                          icon: isFetching
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2),
                                )
                              : const Icon(Icons.open_in_new, size: 16),
                          label: Text(
                              matched != null && !hasNew ? 'Continue' : 'Read'),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                        if (e.sources.length > 1)
                          PopupMenuButton<ScrapedManga>(
                            tooltip: 'Read from another source',
                            icon: const Icon(Icons.expand_more, size: 20),
                            onSelected: (s) => _read(e, s, matched),
                            itemBuilder: (_) => [
                              for (final s in e.sources)
                                PopupMenuItem(
                                    value: s, child: Text(_sourceLabel(e, s))),
                            ],
                          ),
                        if (ScraperService.siteType(p.sourceSite) != 'mangadex')
                          IconButton(
                            icon: const Icon(Icons.playlist_play, size: 20),
                            tooltip: 'Jump to chapter',
                            onPressed: () => _showJumpToChapterDialog(p),
                            visualDensity: VisualDensity.compact,
                          ),
                        if (matched == null)
                          IconButton(
                            icon: isAdding
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2),
                                  )
                                : const Icon(Icons.add_circle_outline),
                            onPressed: isAdding ? null : () => _add(e),
                            visualDensity: VisualDensity.compact,
                          )
                                                else ...[
                          IconButton(
                            icon: Icon(
                              matched.isFavourite ? Icons.favorite : Icons.favorite_border,
                              color: matched.isFavourite ? Colors.redAccent : null,
                              size: 20,
                            ),
                            tooltip: matched.isFavourite ? 'Remove from favourites' : 'Add to favourites',
                            onPressed: () {
                              setState(() => matched.isFavourite = !matched.isFavourite);
                              matched.save();
                            },
                            visualDensity: VisualDensity.compact,
                          ),
                          IconButton(
                            icon: Icon(
                              matched.isFollowing ? Icons.notifications_active : Icons.notifications_none,
                              size: 20,
                            ),
                            tooltip: matched.isFollowing ? 'Stop new-chapter alerts' : 'Get new-chapter alerts',
                            onPressed: () {
                              setState(() => matched.isFollowing = !matched.isFollowing);
                              matched.save();
                              _toast(matched.isFollowing
                                  ? 'You\'ll be alerted about new chapters'
                                  : 'New-chapter alerts off');
                            },
                            visualDensity: VisualDensity.compact,
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_ids.isEmpty) {
      return ValueListenableBuilder<String>(
        valueListenable: CatalogGrower.instance.status,
        builder: (context, status, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: !CatalogGrower.instance.latestReady.value &&
                    _store.length == 0
                ? const Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircularProgressIndicator(),
                      SizedBox(height: 16),
                      Text(
                        'Loading the latest releases…',
                        textAlign: TextAlign.center,
                      ),
                    ],
                  )
                : Text(
              _store.length == 0
                  ? (status.isNotEmpty
                      ? 'Finding series…\nThe first ones show up in a few seconds.'
                      : 'Nothing found yet. Tap refresh to try again.')
                  : 'No series match these filters.',
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
    }

    final index = _libIndex ??= LibraryIndex(_repo.getAll());
    final items = _pageItems.where((e) => e.sources.isNotEmpty).toList();

    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView.builder(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        itemCount: items.length,
        itemBuilder: (context, i) {
          final entry = items[i];
          final e = _toDiscover(entry);
          return KeyedSubtree(
            key: ValueKey(entry.id),
            child: _buildCard(entry, index.find(e.sources), e),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Discover'),
        actions: [
          Badge(
            isLabelVisible: _activeCount > 0,
            label: Text('$_activeCount'),
            child: IconButton(
              icon: const Icon(Icons.tune),
              tooltip: 'Filters',
              onPressed: _openFilters,
            ),
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Update catalogue',
            onPressed: _refresh,
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: TextField(
              controller: _searchController,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'Search titles or alternate names...',
                prefixIcon: const Icon(Icons.search),
                isDense: true,
                suffixIcon: _query.text.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear),
                        onPressed: () {
                          _searchController.clear();
                          _applyQuery(_query.copyWith(text: ''), page: 1);
                        },
                      )
                    : null,
              ),
              onChanged: _onSearchChanged,
            ),
          ),
          ValueListenableBuilder<String>(
            valueListenable: CatalogGrower.instance.status,
            builder: (context, status, _) => status.isEmpty
                ? const SizedBox(height: 2)
                : const LinearProgressIndicator(minHeight: 2),
          ),
          if (_activeCount > 0) _buildActiveFilters(),
          if (_ids.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
              child: Row(
                children: [
                  Text(
                    '${_ids.length} series · page $_page of $_pageCount',
                    style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                  ),
                  const Spacer(),
                  if (_store.topUpdates.value > _topSeen)
                    GestureDetector(
                      onTap: _refresh,
                      child: Text(
                        'New updates · tap to refresh',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                    )
                  else
                    ValueListenableBuilder<String>(
                      valueListenable: CatalogGrower.instance.status,
                      builder: (context, status, _) => Text(
                        status,
                        style: TextStyle(
                            fontSize: 11, color: Colors.grey.shade500),
                      ),
                    ),
                ],
              ),
            ),
          Expanded(child: _buildBody()),
          if (_pageCount > 1)
            _PageBar(
              page: _page,
              pageCount: _pageCount,
              onPage: _goToPage,
              onJump: _jumpDialog,
            ),
        ],
      ),
    );
  }
}

// Page bar:  ‹  1 … 4 [5] 6 … 54  ›

class _PageBar extends StatelessWidget {
  final int page;
  final int pageCount;
  final ValueChanged<int> onPage;
  final VoidCallback onJump;

  const _PageBar({
    required this.page,
    required this.pageCount,
    required this.onPage,
    required this.onJump,
  });

  List<int?> _window() {
    if (pageCount <= 7) return [for (var i = 1; i <= pageCount; i++) i];
    final wanted = <int>{1, pageCount, page - 1, page, page + 1}
      ..removeWhere((p) => p < 1 || p > pageCount);
    final sorted = wanted.toList()..sort();

    final out = <int?>[];
    for (var i = 0; i < sorted.length; i++) {
      if (i > 0 && sorted[i] - sorted[i - 1] > 1) out.add(null);
      out.add(sorted[i]);
    }
    return out;
  }

  Widget _cell(BuildContext context, int? p) {
    final cs = Theme.of(context).colorScheme;
    final selected = p == page;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: p == null || selected ? onJump : () => onPage(p),
      child: Container(
        constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        decoration: BoxDecoration(
          color: selected ? cs.primaryContainer : null,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          p == null ? '…' : '$p',
          style: TextStyle(
            fontWeight: selected ? FontWeight.bold : FontWeight.normal,
            color: selected ? cs.onPrimaryContainer : null,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      elevation: 2,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                icon: const Icon(Icons.chevron_left),
                onPressed: page > 1 ? () => onPage(page - 1) : null,
              ),
              for (final p in _window()) _cell(context, p),
              IconButton(
                icon: const Icon(Icons.chevron_right),
                onPressed: page < pageCount ? () => onPage(page + 1) : null,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// Filter sheet: one tap- include it, 2 taps- exclude it.

class _FilterSheet extends StatefulWidget {
  final CatalogQuery initial;
  const _FilterSheet({required this.initial});

  @override
  State<_FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends State<_FilterSheet> {
  late Set<String> _genres;
  late Set<String> _exclude;
  late Set<String> _types;
  late Set<String> _statuses;
  late bool _matchAll;
  late bool _unknown;
  late double _minStars;
  late CatalogSort _sort;

  @override
  void initState() {
    super.initState();
    final q = widget.initial;
    _genres = {...q.genres};
    _exclude = {...q.excludeGenres};
    _types = {...q.types};
    _statuses = {...q.statuses};
    _matchAll = q.matchAllGenres;
    _unknown = q.includeUnknown;
    _minStars = q.minStars;
    _sort = q.sort;
  }

  void _toggle(Set<String> set, String value) => setState(() {
        if (!set.remove(value)) set.add(value);
      });

  void _cycleGenre(String key) => setState(() {
        if (_genres.contains(key)) {
          _genres.remove(key);
          _exclude.add(key);
        } else if (_exclude.contains(key)) {
          _exclude.remove(key);
        } else {
          _genres.add(key);
        }
      });

  void _reset() => setState(() {
        _genres.clear();
        _exclude.clear();
        _types.clear();
        _statuses.clear();
        _matchAll = false;
        _unknown = false;
        _minStars = 0;
        _sort = CatalogSort.recent;
      });

  Widget _section(String title) => Padding(
        padding: const EdgeInsets.only(top: 14, bottom: 6),
        child: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
      );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _section('Sort by'),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final s in CatalogSort.values)
                          ChoiceChip(
                            label: Text(_sortLabels[s] ?? s.name),
                            selected: _sort == s,
                            onSelected: (_) => setState(() => _sort = s),
                          ),
                      ],
                    ),
                    _section('Type'),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final t in _typeOptions)
                          FilterChip(
                            label: Text(_titleCase(t)),
                            selected: _types.contains(t),
                            onSelected: (_) => _toggle(_types, t),
                          ),
                      ],
                    ),
                    _section('Status'),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final s in _statusOptions)
                          FilterChip(
                            label: Text(_titleCase(s)),
                            selected: _statuses.contains(s),
                            onSelected: (_) => _toggle(_statuses, s),
                          ),
                      ],
                    ),
                    _section('Minimum rating'),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final v in _starOptions)
                          ChoiceChip(
                            label: Text(v == 0 ? 'Any' : '$v★ and up'),
                            selected: _minStars == v,
                            onSelected: (_) => setState(() => _minStars = v),
                          ),
                      ],
                    ),
                    _section('Genres  (tap to include, tap again to exclude)'),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final entry in Taxonomy.genreLabels.entries)
                          FilterChip(
                            label: Text(entry.value),
                            avatar: _exclude.contains(entry.key)
                                ? const Icon(Icons.block, size: 16)
                                : null,
                            selected: _genres.contains(entry.key) ||
                                _exclude.contains(entry.key),
                            selectedColor: _exclude.contains(entry.key)
                                ? scheme.errorContainer
                                : null,
                            onSelected: (_) => _cycleGenre(entry.key),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(value: false, label: Text('Any genre')),
                        ButtonSegment(value: true, label: Text('All genres')),
                      ],
                      selected: {_matchAll},
                      onSelectionChanged: (v) =>
                          setState(() => _matchAll = v.first),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Include series with unknown details'),
                      subtitle: const Text(
                          'Show series whose genre, type or status isn\'t known yet'),
                      value: _unknown,
                      onChanged: (v) => setState(() => _unknown = v),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                TextButton(onPressed: _reset, child: const Text('Reset')),
                const Spacer(),
                FilledButton(
                  onPressed: () => Navigator.pop(
                    context,
                    widget.initial.copyWith(
                      genres: {..._genres},
                      excludeGenres: {..._exclude},
                      types: {..._types},
                      statuses: {..._statuses},
                      matchAllGenres: _matchAll,
                      minStars: _minStars,
                      includeUnknown: _unknown,
                      sort: _sort,
                    ),
                  ),
                  child: const Text('Apply'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}