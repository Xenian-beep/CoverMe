import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher_string.dart';
import '../models/discover_query.dart';
import '../models/scraped_manga.dart';
import '../models/series.dart';
import '../services/mangadex_service.dart';
import '../services/scraper_service.dart';
import '../services/series_matcher.dart';
import '../services/services_repository.dart';
import '../services/update_checker_service.dart';

const _typeOptions = ['manga', 'manhwa', 'manhua'];
const _statusOptions = ['ongoing', 'hiatus', 'completed'];

String _titleCase(String s) => s
    .split(' ')
    .map((w) => w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1)}')
    .join(' ');

class DiscoverScreen extends StatefulWidget {
  const DiscoverScreen({super.key});

  @override
  State<DiscoverScreen> createState() => _DiscoverScreenState();
}

class _DiscoverScreenState extends State<DiscoverScreen> {
  final _repo = SeriesRepository();
  final _searchController = TextEditingController();

  DiscoverQuery _query = const DiscoverQuery();
  bool _loading = true;
  int _loadToken = 0;
  List<DiscoverEntry> _entries = [];
  List<String> _skipped = [];
  Map<String, String> _genreLabels = {}; 
  final Set<String> _fetchingRead = {};
  final Set<String> _adding = {};

  @override
  void initState() {
    super.initState();
    UpdateCheckerService.libraryChanged.addListener(_onLibraryChanged);
    _init();
  }

  @override
  void dispose() {
    UpdateCheckerService.libraryChanged.removeListener(_onLibraryChanged);
    _searchController.dispose();
    super.dispose();
  }

  void _onLibraryChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _init() async {
    await _loadGenreOptions();
    await _load();
  }

  Future<void> _loadGenreOptions() async {
    final labels = <String, String>{};
    var hasMangaDex = false;

    for (final site in ScraperService.supportedSites) {
      if (ScraperService.siteType(site) == 'mangadex') {
        hasMangaDex = true;
        continue;
      }
      final genres = ScraperService.getSiteConfig(site)?['genres'];
      if (genres is List) {
        for (final slug in genres) {
          final label = _titleCase(slug.toString().replaceAll('-', ' '));
          labels[label.toLowerCase()] = label;
        }
      }
    }

    if (hasMangaDex) {
      final tags = await MangaDexService.loadTags();
      for (final t in tags.values) {
        labels[t.label.toLowerCase()] = t.label;
      }
    }

    if (mounted) setState(() => _genreLabels = labels);
  }

  Future<({String name, List<ScrapedManga>? items})> _querySite(String site) async {
    final cfg = ScraperService.getSiteConfig(site);
    final name = (cfg?['displayName'] ?? site).toString();

    if (ScraperService.siteType(site) == 'mangadex') {
      final items = await MangaDexService.search(
        siteKey: site,
        displayName: name,
        query: _query,
        languages: ScraperService.siteLanguages(site),
      );
      return (name: name, items: items);
    }

    final url = ScraperService.listingUrlFor(site, _query);
    if (url == null) return (name: name, items: null); // can't honor these filters

    var items = await ScraperService.fetchListing(listingUrl: url, sourceSite: site);
    final text = _query.text.trim().toLowerCase();
    if (text.isNotEmpty) {
      items = items.where((m) => m.title.toLowerCase().contains(text)).toList();
    }
    return (name: name, items: items);
  }

  Future<void> _load() async {
    final token = ++_loadToken;
    setState(() => _loading = true);

    final results = await Future.wait(ScraperService.supportedSites.map(_querySite));

    final collected = <ScrapedManga>[];
    final skipped = <String>[];
    for (final r in results) {
      if (r.items == null) {
        skipped.add(r.name);
      } else {
        collected.addAll(r.items!);
      }
    }

    final groups = await SeriesMatcher.groupDuplicates(collected);

    if (!mounted || token != _loadToken) return; // a newer search replaced this one
    setState(() {
      _entries = groups.map(DiscoverEntry.new).toList();
      _skipped = skipped;
      _loading = false;
    });
  }

  void _setQuery(DiscoverQuery q) {
    setState(() => _query = q);
    _load();
  }

  Future<void> _openFilters() async {
    final result = await showModalBottomSheet<DiscoverQuery>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _FilterSheet(initial: _query, genreLabels: _genreLabels),
    );
    if (result != null) _setQuery(result);
  }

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

  Future<void> _read(DiscoverEntry e, ScrapedManga source, Series? matched) async {
    if (matched != null) {
      final url = matched.hasUpdate && source.chapterUrl.isNotEmpty
          ? source.chapterUrl
          : source.sourceUrl;
      await _openUrl(url);
      return;
    }

    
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
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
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

  String _categoryFor(String type) {
    switch (type) {
      case 'manhwa':
        return 'Manhwa';
      case 'manhua':
        return 'Manhua';
      default:
        return 'Manga';
    }
  }

  Future<void> _add(DiscoverEntry e) async {
    final key = e.primary.sourceUrl;
    if (_adding.contains(key)) return;
    setState(() => _adding.add(key));

    try {
      // Already have this series (maybe from another source)? Link it instead.
      final existing = await SeriesMatcher.findInLibrary(e.sources, _repo.getAll());
      if (existing != null) {
        for (final s in e.sources) {
          existing.addMirror(s.sourceSite, s.sourceUrl);
        }
        final names = <String>{...existing.altTitleList, ...e.allTitles}
          ..remove(existing.title);
        existing.altTitles = names.join('\n');
        await existing.save();
        _toast('Already in your library — linked this source to “${existing.title}”');
        return;
      }

      final p = e.primary;
      var raw = p.latestChapter;
      if (raw.isEmpty) {
        raw = await ScraperService.fetchLatestChapter(
              url: p.sourceUrl,
              sourceSite: p.sourceSite,
            ) ??
            '';
      }

      final series = Series(
        title: e.title,
        coverUrl: e.coverSource.coverUrl,
        sourceUrl: p.sourceUrl,
        category: _categoryFor(e.type),
        lastKnownChapter: normalizeChapter(raw),
        sourceSite: p.sourceSite,
        altTitles: e.allTitles.where((t) => t != e.title).join('\n'),
      );
      for (final s in e.sources.skip(1)) {
        series.addMirror(s.sourceSite, s.sourceUrl);
      }

      await _repo.addSeries(series);
      _toast('${e.title} added to library');
    } finally {
      if (mounted) setState(() => _adding.remove(key));
    }
  }

  // ---------- UI ----------

  String _sourceLabel(DiscoverEntry e, ScrapedManga s) {
    final sameSite = e.sources.where((x) => x.sourceSite == s.sourceSite).length > 1;
    return sameSite ? '${s.sourceDisplayName} — ${s.title}' : s.sourceDisplayName;
  }

  Widget _buildActiveFilters() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Wrap(
          spacing: 6,
          runSpacing: 0,
          children: [
            for (final g in _query.genres)
              InputChip(
                label: Text(_genreLabels[g] ?? _titleCase(g)),
                visualDensity: VisualDensity.compact,
                onDeleted: () => _setQuery(
                  _query.copyWith(genres: {..._query.genres}..remove(g)),
                ),
              ),
            for (final t in _query.types)
              InputChip(
                label: Text(_titleCase(t)),
                visualDensity: VisualDensity.compact,
                onDeleted: () => _setQuery(
                  _query.copyWith(types: {..._query.types}..remove(t)),
                ),
              ),
            for (final s in _query.statuses)
              InputChip(
                label: Text(_titleCase(s)),
                visualDensity: VisualDensity.compact,
                onDeleted: () => _setQuery(
                  _query.copyWith(statuses: {..._query.statuses}..remove(s)),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildCard(DiscoverEntry e, Series? matched) {
    final p = e.primary;
    final cover = e.coverSource;
    final isFetching = _fetchingRead.contains(p.sourceUrl);
    final isAdding = _adding.contains(p.sourceUrl);
    final hasNew = matched?.hasUpdate ?? false;
    final description = e.description;

    final siteNames = <String>[];
    for (final s in e.sources) {
      if (!siteNames.contains(s.sourceDisplayName)) siteNames.add(s.sourceDisplayName);
    }

    Widget placeholder() => Container(width: 64, height: 90, color: Colors.grey.shade300);

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: cover.coverUrl.isNotEmpty
                  ? Image.network(
                      cover.coverUrl,
                      width: 64,
                      height: 90,
                      fit: BoxFit.cover,
                      headers: cover.referer.isNotEmpty ? {'Referer': cover.referer} : null,
                      errorBuilder: (_, __, ___) => placeholder(),
                    )
                  : placeholder(),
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
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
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
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    children: [
                      for (final n in siteNames) _smallChip(n),
                      if (e.type.isNotEmpty) _smallChip(_titleCase(e.type)),
                      if (e.status.isNotEmpty) _smallChip(_titleCase(e.status)),
                      for (final g in e.genres.take(3)) _smallChip(g),
                    ],
                  ),
                  if (description.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      description,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      OutlinedButton.icon(
                        onPressed: isFetching ? null : () => _read(e, p, matched),
                        icon: isFetching
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.open_in_new, size: 16),
                        label: Text(matched != null && !hasNew ? 'Continue' : 'Read'),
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
                              PopupMenuItem(value: s, child: Text(_sourceLabel(e, s))),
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
                                  child: CircularProgressIndicator(strokeWidth: 2),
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
                          onPressed: () {
                            matched.isFavourite = !matched.isFavourite;
                            matched.save();
                          },
                          visualDensity: VisualDensity.compact,
                        ),
                        IconButton(
                          icon: Icon(
                            matched.isFollowing ? Icons.bookmark : Icons.bookmark_border,
                            size: 20,
                          ),
                          onPressed: () {
                            matched.isFollowing = !matched.isFollowing;
                            matched.save();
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
    );
  }

  Widget _smallChip(String label) => Chip(
        label: Text(label, style: const TextStyle(fontSize: 10)),
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      );

  @override
  Widget build(BuildContext context) {
    final index = LibraryIndex(_repo.getAll());
    final activeCount =
        _query.genres.length + _query.types.length + _query.statuses.length;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Discover'),
        actions: [
          Badge(
            isLabelVisible: activeCount > 0,
            label: Text('$activeCount'),
            child: IconButton(
              icon: const Icon(Icons.tune),
              tooltip: 'Filters',
              onPressed: _openFilters,
            ),
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh',
            onPressed: _loading ? null : _load,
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
                hintText: 'Search titles...',
                prefixIcon: const Icon(Icons.search),
                isDense: true,
                suffixIcon: _query.text.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear),
                        onPressed: () {
                          _searchController.clear();
                          _setQuery(_query.copyWith(text: ''));
                        },
                      )
                    : null,
              ),
              onSubmitted: (v) => _setQuery(_query.copyWith(text: v.trim())),
            ),
          ),
          if (activeCount > 0) _buildActiveFilters(),
          if (_skipped.isNotEmpty && !_loading)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Not included for these filters: ${_skipped.join(', ')}',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                ),
              ),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _entries.isEmpty
                    ? const Center(child: Text('No manga found'))
                    : RefreshIndicator(
                        onRefresh: _load,
                        child: ListView.builder(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          itemCount: _entries.length,
                          itemBuilder: (context, i) {
                            final e = _entries[i];
                            return _buildCard(e, index.find(e.sources));
                          },
                        ),
                      ),
          ),
        ],
      ),
    );
  }
}

class _FilterSheet extends StatefulWidget {
  final DiscoverQuery initial;
  final Map<String, String> genreLabels;

  const _FilterSheet({required this.initial, required this.genreLabels});

  @override
  State<_FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends State<_FilterSheet> {
  late Set<String> _genres;
  late Set<String> _types;
  late Set<String> _statuses;
  late bool _matchAll;

  @override
  void initState() {
    super.initState();
    _genres = {...widget.initial.genres};
    _types = {...widget.initial.types};
    _statuses = {...widget.initial.statuses};
    _matchAll = widget.initial.matchAllGenres;
  }

  void _toggle(Set<String> set, String value) {
    setState(() {
      if (!set.add(value)) set.remove(value);
    });
  }

  @override
  Widget build(BuildContext context) {
    final genreKeys = widget.genreLabels.keys.toList()..sort();

    return SizedBox(
      height: MediaQuery.of(context).size.height * 0.8,
      child: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              children: [
                Text('Type', style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 8),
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
                const SizedBox(height: 16),
                Text('Status', style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 8),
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
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: Text('Genres', style: Theme.of(context).textTheme.titleSmall),
                    ),
                    const Text('Match all'),
                    Switch(
                      value: _matchAll,
                      onChanged: (v) => setState(() => _matchAll = v),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final key in genreKeys)
                      FilterChip(
                        label: Text(widget.genreLabels[key]!),
                        selected: _genres.contains(key),
                        onSelected: (_) => _toggle(_genres, key),
                      ),
                  ],
                ),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Row(
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(
                      context,
                      DiscoverQuery(text: widget.initial.text),
                    ),
                    child: const Text('Reset'),
                  ),
                  const Spacer(),
                  FilledButton(
                    onPressed: () => Navigator.pop(
                      context,
                      DiscoverQuery(
                        text: widget.initial.text,
                        genres: _genres,
                        matchAllGenres: _matchAll,
                        types: _types,
                        statuses: _statuses,
                      ),
                    ),
                    child: const Text('Apply'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}