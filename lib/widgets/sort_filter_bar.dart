import 'package:flutter/material.dart';
import 'package:hive/hive.dart';

import '../models/series.dart';

enum SortOption { titleAsc, dateAddedNewest, dateAddedOldest, updatesFirst }

enum LibraryFilter { all, updates, following, favourites }

extension SortOptionLabel on SortOption {
  String get label => switch (this) {
        SortOption.titleAsc => 'Title (A–Z)',
        SortOption.dateAddedNewest => 'Newest added',
        SortOption.dateAddedOldest => 'Oldest added',
        SortOption.updatesFirst => 'New chapters first',
      };
}

extension LibraryFilterLabel on LibraryFilter {
  String get label => switch (this) {
        LibraryFilter.all => 'All',
        LibraryFilter.updates => 'New chapters',
        LibraryFilter.following => 'Following',
        LibraryFilter.favourites => 'Favourites',
      };
}

// Sorts a copy of [input]; the original list is left alone.
List<Series> sortSeries(List<Series> input, SortOption sort) {
  final list = [...input];
  int byTitle(Series a, Series b) =>
      a.title.toLowerCase().compareTo(b.title.toLowerCase());

  switch (sort) {
    case SortOption.titleAsc:
      list.sort(byTitle);
    case SortOption.dateAddedNewest:
      list.sort((a, b) => b.addedDate.compareTo(a.addedDate));
    case SortOption.dateAddedOldest:
      list.sort((a, b) => a.addedDate.compareTo(b.addedDate));
    case SortOption.updatesFirst:
      list.sort((a, b) {
        final u = (b.hasUpdate ? 1 : 0) - (a.hasUpdate ? 1 : 0);
        return u != 0 ? u : byTitle(a, b);
      });
  }
  return list;
}

bool matchesFilter(Series s, LibraryFilter f) => switch (f) {
      LibraryFilter.all => true,
      LibraryFilter.updates => s.hasUpdate,
      LibraryFilter.following => s.isFollowing,
      LibraryFilter.favourites => s.isFavourite,
    };

// Remembers list/grid and sort order between launches. Shared by Home and Favourites so both screens behave the same.
class ViewPrefs {
  static Box? get _box =>
      Hive.isBoxOpen('configBox') ? Hive.box('configBox') : null;

  static bool get grid => _box?.get('libraryGrid', defaultValue: false) == true;
  static set grid(bool v) => _box?.put('libraryGrid', v);

  static SortOption get sort {
    final name = _box?.get('librarySort');
    return SortOption.values.firstWhere(
      (s) => s.name == name,
      orElse: () => SortOption.dateAddedNewest,
    );
  }

  static set sort(SortOption v) => _box?.put('librarySort', v.name);
}

// Filter chips (with counts), a sort menu and a list/grid switch. Everything is optional: leave [filters] empty to show only sorting.
class SortFilterBar extends StatelessWidget {
  final List<LibraryFilter> filters;
  final LibraryFilter filter;
  final ValueChanged<LibraryFilter>? onFilter;
  final Map<LibraryFilter, int> counts;

  final SortOption sort;
  final ValueChanged<SortOption> onSort;

  final List<String> categories;
  final String? category;
  final ValueChanged<String?>? onCategory;

  final bool grid;
  final VoidCallback? onToggleView;

  const SortFilterBar({
    super.key,
    this.filters = const [],
    this.filter = LibraryFilter.all,
    this.onFilter,
    this.counts = const {},
    required this.sort,
    required this.onSort,
    this.categories = const [],
    this.category,
    this.onCategory,
    this.grid = false,
    this.onToggleView,
  });

  String _chipLabel(LibraryFilter f) {
    final n = counts[f];
    if (n == null) return f.label;
    if (f != LibraryFilter.all && n == 0) return f.label;
    return '${f.label} $n';
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 4, 0),
          child: Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final f in filters)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ChoiceChip(
                            label: Text(_chipLabel(f)),
                            selected: filter == f,
                            showCheckmark: false,
                            onSelected: (_) => onFilter?.call(f),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              PopupMenuButton<SortOption>(
                icon: const Icon(Icons.sort),
                tooltip: 'Sort: ${sort.label}',
                onSelected: onSort,
                itemBuilder: (_) => [
                  for (final s in SortOption.values)
                    CheckedPopupMenuItem<SortOption>(
                      value: s,
                      checked: s == sort,
                      child: Text(s.label),
                    ),
                ],
              ),
              if (onToggleView != null)
                IconButton(
                  icon: Icon(grid ? Icons.view_list : Icons.grid_view),
                  tooltip: grid ? 'List view' : 'Grid view',
                  onPressed: onToggleView,
                ),
            ],
          ),
        ),
        if (categories.length > 1 && onCategory != null)
          SizedBox(
            height: 40,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: const Text('Any category'),
                    selected: category == null,
                    showCheckmark: false,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => onCategory!(null),
                  ),
                ),
                for (final c in categories)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(c),
                      selected: category == c,
                      showCheckmark: false,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => onCategory!(category == c ? null : c),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}