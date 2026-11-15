import 'package:flutter/material.dart';

import '../models/series.dart';
import '../services/services_repository.dart';
import '../services/update_checker_service.dart';
import '../widgets/series_card.dart';
import '../widgets/series_grid_tile.dart';
import '../widgets/sort_filter_bar.dart';
import 'series_detail_screen.dart';

class FavouritesScreen extends StatefulWidget {
  const FavouritesScreen({super.key});

  @override
  State<FavouritesScreen> createState() => _FavouritesScreenState();
}

class _FavouritesScreenState extends State<FavouritesScreen> {
  final SeriesRepository _repo = SeriesRepository();
  SortOption _sort = ViewPrefs.sort;
  bool _grid = ViewPrefs.grid;

  @override
  void initState() {
    super.initState();
    UpdateCheckerService.libraryChanged.addListener(_onLibraryChanged);
  }

  @override
  void dispose() {
    UpdateCheckerService.libraryChanged.removeListener(_onLibraryChanged);
    super.dispose();
  }

  void _onLibraryChanged() {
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

  @override
  Widget build(BuildContext context) {
    final favourites = sortSeries(_repo.getFavourites(), _sort);
    final columns = (MediaQuery.of(context).size.width ~/ 120).clamp(3, 6).toInt();

    return Scaffold(
      appBar: AppBar(title: const Text('Favourites')),
      body: favourites.isEmpty
          ? _buildEmptyState(context)
          : Column(
              children: [
                SortFilterBar(
                  sort: _sort,
                  onSort: (s) {
                    ViewPrefs.sort = s;
                    setState(() => _sort = s);
                  },
                  grid: _grid,
                  onToggleView: () {
                    ViewPrefs.grid = !_grid;
                    setState(() => _grid = !_grid);
                  },
                ),
                Expanded(
                  child: _grid
                      ? GridView.builder(
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: columns,
                            mainAxisSpacing: 10,
                            crossAxisSpacing: 10,
                            childAspectRatio: 0.62,
                          ),
                          itemCount: favourites.length,
                          itemBuilder: (context, i) => SeriesGridTile(
                            series: favourites[i],
                            onFavouriteToggle: () => _toggleFavourite(favourites[i]),
                            onTap: () => _open(favourites[i]),
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.only(bottom: 16),
                          itemCount: favourites.length,
                          itemBuilder: (context, i) => SeriesCard(
                            series: favourites[i],
                            onFavouriteToggle: () => _toggleFavourite(favourites[i]),
                            onTap: () => _open(favourites[i]),
                          ),
                        ),
                ),
              ],
            ),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.favorite_border,
              size: 72,
              color: colorScheme.primary.withValues(alpha: 0.4),
            ),
            const SizedBox(height: 20),
            Text(
              'No favourites yet',
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              'Tap the heart on any series to add it here',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}