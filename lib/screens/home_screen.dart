import 'package:flutter/material.dart';

import '../main.dart';
import '../models/series.dart';
import '../services/scraper_service.dart';
import '../services/services_repository.dart';
import '../services/update_checker_service.dart';
import '../widgets/home_shelf.dart';
import '../widgets/series_card.dart';
import '../widgets/series_grid_tile.dart';
import '../widgets/series_quick_actions.dart';
import '../widgets/sort_filter_bar.dart';
import 'add_series_screen.dart';
import 'series_detail_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  final SeriesRepository _repo = SeriesRepository();
  final TextEditingController _searchController = TextEditingController();

  SortOption _sort = ViewPrefs.sort;
  LibraryFilter _filter = LibraryFilter.all;
  String? _category;
  bool _grid = ViewPrefs.grid;
  bool _searching = false;
  String _search = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    UpdateCheckerService.libraryChanged.addListener(_onLibraryChanged);
    UpdateCheckerService.refreshAll(); // checks for new chapters on app open
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    UpdateCheckerService.libraryChanged.removeListener(_onLibraryChanged);
    _searchController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      UpdateCheckerService.refreshAll(); // also checks when returning to the app
    }
  }

  void _onLibraryChanged() {
    if (mounted) setState(() {});
  }

  // ---------- actions ----------

  Future<void> _goToAddScreen() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const AddSeriesScreen()),
    );
    if (mounted) setState(() {});
  }

  Future<void> _open(Series series) async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => SeriesDetailScreen(series: series)),
    );
    if (mounted) setState(() {});
  }

  void _toggleFavourite(Series series) {
    setState(() {
      series.isFavourite = !series.isFavourite;
      series.save();
    });
  }

  void _showActions(Series series) {
    showSeriesQuickActions(context, series, onOpen: () => _open(series));
  }

  void _clearFilters() {
    setState(() {
      _filter = LibraryFilter.all;
      _category = null;
      _search = '';
      _searching = false;
      _searchController.clear();
    });
  }

  // ---------- data ----------

  List<Series> _visible(List<Series> all) {
    final q = _search.trim().toLowerCase();
    final list = all.where((s) {
      if (!matchesFilter(s, _filter)) return false;
      if (_category != null && s.category != _category) return false;
      if (q.isNotEmpty) {
        final hay = '${s.title}\n${s.altTitles}'.toLowerCase();
        if (!hay.contains(q)) return false;
      }
      return true;
    }).toList();
    return sortSeries(list, _sort);
  }

  // ---------- shelves ----------

  double? _num(String raw) => double.tryParse(normalizeChapter(raw));

  String _siteName(Series s) {
    if (s.sourceSite.isEmpty) return '';
    return (ScraperService.getSiteConfig(s.sourceSite)?['displayName'] ?? '')
        .toString();
  }

  // How many chapters are out that I haven't read. Only known when both numbers are plain; 0 otherwise.
  int _behind(Series s) {
    final known = _num(s.lastKnownChapter);
    final read = _num(s.lastReadChapter);
    if (known == null || read == null || known <= read) return 0;
    return (known - read).ceil().clamp(1, 999).toInt();
  }

  // How far through the series I am, as far as the numbers show.
  double? _progress(Series s) {
    final known = _num(s.lastKnownChapter);
    final read = _num(s.lastReadChapter);
    if (known == null || read == null || known <= 0) return null;
    return (read / known).clamp(0.0, 1.0).toDouble();
  }

  int _byTitle(Series a, Series b) =>
      a.title.toLowerCase().compareTo(b.title.toLowerCase());

  // Series I've started, the one I read last first.
  List<ShelfItem> _continueItems(List<Series> all) {
    final list = all.where((s) => s.hasProgress).toList()
      ..sort((a, b) {
        final t = b.lastReadAt.compareTo(a.lastReadAt);
        return t != 0 ? t : b.addedDate.compareTo(a.addedDate);
      });

    return [
      for (final s in list)
        ShelfItem(
          s,
          badge: 'Ch. ${normalizeChapter(s.lastReadChapter)}',
          chip: _behind(s) > 0 ? '+${_behind(s)}' : '',
          caption: s.hasUpdate
              ? 'Ch. ${normalizeChapter(s.lastKnownChapter)} is out'
              : 'Up to date',
          progress: _progress(s),
        ),
    ];
  }

  // Series with a chapter I haven't read; the ones I read most recently first.
  List<ShelfItem> _newItems(List<Series> updated) {
    final list = [...updated]..sort((a, b) {
        final t = b.lastReadAt.compareTo(a.lastReadAt);
        return t != 0 ? t : _byTitle(a, b);
      });

    return [
      for (final s in list)
        ShelfItem(
          s,
          badge: 'Ch. ${normalizeChapter(s.lastKnownChapter)}',
          chip: _behind(s) > 0 ? '+${_behind(s)}' : 'NEW',
          caption: _siteName(s),
        ),
    ];
  }

  // Favourites, the ones with something new first.
  List<ShelfItem> _favouriteItems(List<Series> all) {
    final list = all.where((s) => s.isFavourite).toList()
      ..sort((a, b) {
        final u = (b.hasUpdate ? 1 : 0) - (a.hasUpdate ? 1 : 0);
        return u != 0 ? u : _byTitle(a, b);
      });

    return [
      for (final s in list)
        ShelfItem(
          s,
          badge: s.lastKnownChapter.isEmpty
              ? ''
              : 'Ch. ${normalizeChapter(s.lastKnownChapter)}',
          chip: s.hasUpdate ? 'NEW' : '',
          caption: _siteName(s),
        ),
    ];
  }

  // ---------- UI pieces ----------

  Widget _buildEmptyState(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.auto_stories_outlined,
              size: 72,
              color: colorScheme.primary.withValues(alpha: 0.4),
            ),
            const SizedBox(height: 20),
            Text(
              'Your library is empty',
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              'Add manga, manhwa, or webtoons you follow\nand jump straight to their source to read',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _goToAddScreen,
              icon: const Icon(Icons.add),
              label: const Text('Add your first series'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNoMatches(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.filter_alt_off_outlined,
                size: 56, color: cs.primary.withValues(alpha: 0.4)),
            const SizedBox(height: 12),
            const Text('No series match', style: TextStyle(fontSize: 16)),
            const SizedBox(height: 12),
            FilledButton.tonal(
              onPressed: _clearFilters,
              child: const Text('Clear filters'),
            ),
          ],
        ),
      ),
    );
  }

  // Shown instead of the shelf when there is nothing new.
  Widget _buildCaughtUp(BuildContext context, int total) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: cs.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            Icon(Icons.check_circle_outline, color: cs.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                "You're all caught up · $total series",
                style: TextStyle(color: cs.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // Title row above the library list or grid.
  Widget _buildLibraryHeader(BuildContext context, int shown, int total) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Row(
        children: [
          Text(
            'Library',
            style: Theme.of(context)
                .textTheme
                .titleMedium
                ?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(width: 8),
          Text(
            shown == total ? '$total' : '$shown of $total',
            style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13),
          ),
        ],
      ),
    );
  }

  Widget _searchField() => TextField(
        controller: _searchController,
        autofocus: true,
        decoration: const InputDecoration(
          hintText: 'Search your library…',
          filled: false,
          border: InputBorder.none,
        ),
        onChanged: (v) => setState(() => _search = v),
      );

  PreferredSizeWidget _refreshBar() => PreferredSize(
        preferredSize: const Size.fromHeight(3),
        child: ValueListenableBuilder<bool>(
          valueListenable: UpdateCheckerService.isRefreshing,
          builder: (_, refreshing, _) => refreshing
              ? const LinearProgressIndicator(minHeight: 3)
              : const SizedBox(height: 3),
        ),
      );

  List<Widget> _appBarActions({bool search = true}) => [
        if (search)
          IconButton(
            icon: Icon(_searching ? Icons.close : Icons.search),
            tooltip: _searching ? 'Close search' : 'Search library',
            onPressed: () => setState(() {
              _searching = !_searching;
              if (!_searching) {
                _search = '';
                _searchController.clear();
              }
            }),
          ),
        IconButton(
          icon: Icon(
            themeModeNotifier.value == ThemeMode.dark
                ? Icons.light_mode
                : Icons.dark_mode,
          ),
          tooltip: 'Toggle theme',
          onPressed: () {
            setState(() {
              themeModeNotifier.value =
                  themeModeNotifier.value == ThemeMode.dark
                      ? ThemeMode.light
                      : ThemeMode.dark;
            });
          },
        ),
      ];

  @override
  Widget build(BuildContext context) {
    final all = _repo.getAll();
    final updated = sortSeries(all.where((s) => s.hasUpdate).toList(),
        SortOption.titleAsc);
    final visible = _visible(all);
    final continueItems = _continueItems(all);
    final favouriteItems = _favouriteItems(all);

    final categories = <String>{
      for (final s in all)
        if (s.category.isNotEmpty) s.category,
    }.toList()
      ..sort();
    if (_category != null && !categories.contains(_category)) _category = null;

    final counts = {
      LibraryFilter.all: all.length,
      LibraryFilter.updates: updated.length,
      LibraryFilter.following: all.where((s) => s.isFollowing).length,
      LibraryFilter.favourites: all.where((s) => s.isFavourite).length,
    };

    final showBanner =
        _filter == LibraryFilter.all && _category == null && _search.isEmpty;
    final width = MediaQuery.of(context).size.width;
    final columns = (width ~/ 120).clamp(3, 6).toInt();

    Widget cardFor(Series s) => SeriesCard(
          series: s,
          onFavouriteToggle: () => _toggleFavourite(s),
          onTap: () => _open(s),
          onLongPress: () => _showActions(s),
        );

    Widget tileFor(Series s) => SeriesGridTile(
          series: s,
          onFavouriteToggle: () => _toggleFavourite(s),
          onTap: () => _open(s),
          onLongPress: () => _showActions(s),
        );

    return Scaffold(
      // With an empty library there is nothing to scroll, so a plain bar will do.
      appBar: all.isEmpty
          ? AppBar(
              title: const Text('Library'),
              bottom: _refreshBar(),
              actions: _appBarActions(search: false),
            )
          : null,
      body: all.isEmpty
          ? _buildEmptyState(context)
          : RefreshIndicator(
              onRefresh: () async {
                await UpdateCheckerService.refreshAll(force: true);
              },
              child: CustomScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  // Slides away when scrolling down and comes back on the first scroll up.
                  if (_searching)
                    SliverAppBar(
                      floating: true,
                      snap: true,
                      title: _searchField(),
                      bottom: _refreshBar(),
                      actions: _appBarActions(),
                    )
                  else
                    SliverAppBar.medium(
                      floating: true,
                      snap: true,
                      title: const Text('Library'),
                      bottom: _refreshBar(),
                      actions: _appBarActions(),
                    ),
                  if (showBanner) ...[
                    SliverToBoxAdapter(
                      child: HomeShelf(
                        title: 'Continue reading',
                        items: continueItems,
                        onOpen: _open,
                        onLongPress: _showActions,
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: updated.isEmpty
                          ? _buildCaughtUp(context, all.length)
                          : HomeShelf(
                              title: 'New chapters',
                              items: _newItems(updated),
                              onOpen: _open,
                              onLongPress: _showActions,
                              onSeeAll: () =>
                                  setState(() => _filter = LibraryFilter.updates),
                            ),
                    ),
                    SliverToBoxAdapter(
                      child: HomeShelf(
                        title: 'Favourites',
                        items: favouriteItems,
                        onOpen: _open,
                        onLongPress: _showActions,
                        onSeeAll: () =>
                            setState(() => _filter = LibraryFilter.favourites),
                      ),
                    ),
                  ],
                  SliverToBoxAdapter(
                    child: _buildLibraryHeader(context, visible.length, all.length),
                  ),
                  SliverToBoxAdapter(
                    child: SortFilterBar(
                      filters: LibraryFilter.values,
                      filter: _filter,
                      onFilter: (f) => setState(() => _filter = f),
                      counts: counts,
                      sort: _sort,
                      onSort: (s) {
                        ViewPrefs.sort = s;
                        setState(() => _sort = s);
                      },
                      categories: categories,
                      category: _category,
                      onCategory: (c) => setState(() => _category = c),
                      grid: _grid,
                      onToggleView: () {
                        ViewPrefs.grid = !_grid;
                        setState(() => _grid = !_grid);
                      },
                    ),
                  ),
                  if (visible.isEmpty)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: _buildNoMatches(context),
                    )
                  else if (_grid)
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 88),
                      sliver: SliverGrid(
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: columns,
                          mainAxisSpacing: 10,
                          crossAxisSpacing: 10,
                          childAspectRatio: 0.62,
                        ),
                        delegate: SliverChildBuilderDelegate(
                          (context, i) => KeyedSubtree(
                            key: ObjectKey(visible[i]),
                            child: tileFor(visible[i]),
                          ),
                          childCount: visible.length,
                        ),
                      ),
                    )
                  else
                    SliverPadding(
                      padding: const EdgeInsets.only(top: 4, bottom: 88),
                      sliver: SliverList(
                        delegate: SliverChildBuilderDelegate(
                          (context, i) => KeyedSubtree(
                            key: ObjectKey(visible[i]),
                            child: cardFor(visible[i]),
                          ),
                          childCount: visible.length,
                        ),
                      ),
                    ),
                ],
              ),
            ),
      floatingActionButton: FloatingActionButton(
        onPressed: _goToAddScreen,
        child: const Icon(Icons.add),
      ),
    );
  }
}