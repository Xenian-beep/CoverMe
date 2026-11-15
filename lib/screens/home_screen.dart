import 'package:flutter/material.dart';

import '../main.dart';
import '../models/series.dart';
import '../services/services_repository.dart';
import '../services/update_checker_service.dart';
import '../widgets/cover_image.dart';
import '../widgets/series_card.dart';
import '../widgets/series_grid_tile.dart';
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

  // Top of the page: either a strip of series with new chapters, or a short "all caught up" note.
  Widget _buildBanner(BuildContext context, List<Series> updated, int total) {
    final cs = Theme.of(context).colorScheme;

    if (updated.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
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

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 12),
        decoration: BoxDecoration(
          color: cs.primaryContainer,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.fiber_new, color: cs.onPrimaryContainer),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    updated.length == 1
                        ? '1 series has a new chapter'
                        : '${updated.length} series have new chapters',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: cs.onPrimaryContainer,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () =>
                      setState(() => _filter = LibraryFilter.updates),
                  child: const Text('See all'),
                ),
              ],
            ),
            const SizedBox(height: 6),
            SizedBox(
              height: 152,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: updated.length > 10 ? 10 : updated.length,
                separatorBuilder: (_, __) => const SizedBox(width: 10),
                itemBuilder: (context, i) {
                  final s = updated[i];
                  return GestureDetector(
                    onTap: () => _open(s),
                    child: SizedBox(
                      width: 84,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          CoverImage(
                            url: s.coverUrl,
                            sourceSite: s.sourceSite,
                            width: 84,
                            height: 112,
                            radius: 10,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Ch. ${s.lastKnownChapter}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: cs.onPrimaryContainer,
                            ),
                          ),
                          Text(
                            s.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10,
                              color: cs.onPrimaryContainer
                                  .withValues(alpha: 0.75),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final all = _repo.getAll();
    final updated = sortSeries(all.where((s) => s.hasUpdate).toList(),
        SortOption.titleAsc);
    final visible = _visible(all);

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
        );

    Widget tileFor(Series s) => SeriesGridTile(
          series: s,
          onFavouriteToggle: () => _toggleFavourite(s),
          onTap: () => _open(s),
        );

    return Scaffold(
      appBar: AppBar(
        title: _searching
            ? TextField(
                controller: _searchController,
                autofocus: true,
                decoration: const InputDecoration(
                  hintText: 'Search your library…',
                  filled: false,
                  border: InputBorder.none,
                ),
                onChanged: (v) => setState(() => _search = v),
              )
            : const Text('Manga Tracker'),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(3),
          child: ValueListenableBuilder<bool>(
            valueListenable: UpdateCheckerService.isRefreshing,
            builder: (_, refreshing, _) => refreshing
                ? const LinearProgressIndicator(minHeight: 3)
                : const SizedBox(height: 3),
          ),
        ),
        actions: [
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
        ],
      ),
      body: all.isEmpty
          ? _buildEmptyState(context)
          : RefreshIndicator(
              onRefresh: () async {
                await UpdateCheckerService.refreshAll(force: true);
              },
              child: CustomScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  if (showBanner)
                    SliverToBoxAdapter(
                      child: _buildBanner(context, updated, all.length),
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