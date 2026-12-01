import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher_string.dart';
import '../models/chapter.dart';
import '../models/scraped_manga.dart';
import '../models/series.dart';
import '../services/library_service.dart';
import '../services/scraper_service.dart';
import '../services/series_detail_service.dart';
import '../services/update_checker_service.dart';
import '../widgets/cover_image.dart';
import 'add_series_screen.dart';

String _titleCase(String s) => s
    .split(' ')
    .map((w) => w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1)}')
    .join(' ');

class SeriesDetailScreen extends StatefulWidget {
  // In the library (progress, favourite, follow...).
  final Series? series;

  // A Discover result. If [series] is null this is a preview with "Add to library".
  final DiscoverEntry? entry;

  const SeriesDetailScreen({super.key, this.series, this.entry})
      : assert(series != null || entry != null);

  @override
  State<SeriesDetailScreen> createState() => _SeriesDetailScreenState();
}

class _SeriesDetailScreenState extends State<SeriesDetailScreen> {
  Series? _series;
  DiscoverEntry? _entry;

  String _description = '';
  List<String> _genres = [];
  String _status = '';

  bool _loadingChapters = true;
  List<ChapterGroup> _chapters = [];
  List<ChapterGroup> _ascending = []; // numbered chapters, oldest first
  List<String> _languages = [];
  String? _langFilter; // null = all languages

  bool _descExpanded = false;
  bool _checkingUpdate = false;
  bool _opening = false;
  bool _adding = false;
  bool _wasDeleted = false;

  @override
  void initState() {
    super.initState();
    _series = widget.series;
    _entry = widget.entry;

    _description = _series?.description ?? '';
    if (_description.isEmpty) _description = _entry?.description ?? '';
    _genres = _entry?.genres ?? [];
    _status = _entry?.status ?? '';

    _loadInfo();
    _loadChapters();
  }

  // ---------- derived data ----------

  String get _title => _series?.title ?? _entry!.title;

  String get _coverUrl {
    final s = _series;
    if (s != null && s.coverUrl.isNotEmpty) return s.coverUrl;
    return _entry?.coverSource.coverUrl ?? '';
  }

  String get _coverSite => _series?.sourceSite ?? _entry?.coverSource.sourceSite ?? '';

  List<({String site, String url})> get _sources {
    final s = _series;
    if (s != null) {
      return [for (final x in s.allSources) (site: x[0], url: x[1])];
    }
    return [for (final x in _entry!.sources) (site: x.sourceSite, url: x.sourceUrl)];
  }

  String _siteName(String site) =>
      (ScraperService.getSiteConfig(site)?['displayName'] ?? site).toString();

  double? get _readValue =>
      double.tryParse(normalizeChapter(_series?.lastReadChapter ?? ''));

  // ---------- loading ----------

  Future<void> _loadInfo() async {
    final first = _sources.first;
    final needsInfo =
        ScraperService.siteType(first.site) == 'mangadex' || _description.isEmpty;
    if (!needsInfo) return;

    final info = await SeriesDetailService.fetchInfo(first.site, first.url);
    if (!mounted || info == null) return;

    setState(() {
      if (_description.isEmpty && info.description.isNotEmpty) {
        _description = info.description;
        final s = _series;
        if (s != null) {
          s.description = info.description;
          s.save();
        }
      }
      if (_genres.isEmpty) _genres = info.genres;
      if (_status.isEmpty) _status = info.status;
    });
  }

  Future<void> _loadChapters() async {
    setState(() => _loadingChapters = true);

    final groups = await SeriesDetailService.fetchChapters(_sources);
    if (!mounted) return;

    final langs = <String>{};
    for (final g in groups) {
      for (final v in g.versions) {
        langs.add(v.language);
      }
    }
    final pref = SeriesDetailService.preferredLanguages();
    final sortedLangs = langs.toList()
      ..sort((a, b) {
        final ia = pref.contains(a) ? pref.indexOf(a) : 999;
        final ib = pref.contains(b) ? pref.indexOf(b) : 999;
        return ia != ib ? ia.compareTo(ib) : a.compareTo(b);
      });

    final ascending = groups.where((g) => g.value != null).toList()
      ..sort((a, b) => a.value!.compareTo(b.value!));

    setState(() {
      _chapters = groups;
      _ascending = ascending;
      _languages = sortedLangs;
      if (_langFilter != null && !langs.contains(_langFilter)) _langFilter = null;
      _loadingChapters = false;
    });
  }

  // ---------- opening chapters ----------

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openUrl(String url) async {
    if (await canLaunchUrlString(url)) {
      await launchUrlString(url, mode: LaunchMode.externalApplication);
    } else {
      _snack('Could not open that link');
    }
  }

  //Which Versions of a chapter to show: respects the language filter preferred first.
  List<ChapterVersion> _versionsOf(ChapterGroup g) {
    final pref = SeriesDetailService.preferredLanguages();
    final list = g.versions
        .where((v) => _langFilter == null || v.language == _langFilter)
        .toList();
    list.sort((a, b) {
      final ia = pref.contains(a.language) ? pref.indexOf(a.language) : 999;
      final ib = pref.contains(b.language) ? pref.indexOf(b.language) : 999;
      return ia != ib ? ia.compareTo(ib) : a.language.compareTo(b.language);
    });
    return list;
  }

  void _markProgress(ChapterGroup g) {
    final s = _series;
    if (s == null) return;

    final value = g.value;
    final current = double.tryParse(normalizeChapter(s.lastReadChapter));
    setState(() {
      if (value != null && (current == null || value > current)) {
        s.lastReadChapter = g.number;
      }
      // Opening any chapter counts as reading, even one I'd already read: it puts the series first on Home's "Continue reading".
      s.lastReadAt = DateTime.now().millisecondsSinceEpoch;
      s.save();
    });
  }

  Future<void> _openChapter(ChapterGroup g, ChapterVersion v) async {
    await _openUrl(v.url);
    _markProgress(g);
  }

  ({ChapterGroup group, ChapterVersion version})? _nextTarget() {
    if (_ascending.isEmpty) return null;

    final read = _readValue;
    final group = read == null
        ? _ascending.first
        : _ascending.firstWhere((g) => g.value! > read, orElse: () => _ascending.last);

    final versions = _versionsOf(group);
    if (versions.isEmpty) return null;
    return (group: group, version: versions.first);
  }

  String _readLabel() {
    final hasProgress = (_series?.lastReadChapter ?? '').isNotEmpty;
    final target = _nextTarget();
    if (target != null) {
      return '${hasProgress ? 'Continue' : 'Start'} · ${target.group.label}';
    }
    return hasProgress ? 'Continue' : 'Read';
  }

  Future<void> _readPressed() async {
    final target = _nextTarget();
    if (target != null) {
      await _openChapter(target.group, target.version);
      return;
    }

    // No chapter list for these sources: fall back to the site itself.
    final first = _sources.first;
    setState(() => _opening = true);
    final s = _series;
    String? url;
    if (s != null && s.lastReadChapter.isNotEmpty) {
      url = first.url; // continuing: the series page is the safest landing
    } else {
      url = await ScraperService.fetchFirstChapterUrl(
        seriesUrl: first.url,
        sourceSite: first.site,
      );
    }
    if (mounted) setState(() => _opening = false);
    await _openUrl(url ?? first.url);
  }

  // ---------- library actions ----------

  Future<void> _addToLibrary() async {
    final e = _entry;
    if (e == null || _adding) return;
    setState(() => _adding = true);

    final result = await LibraryService.addEntry(e);
    if (!mounted) return;

    setState(() {
      _series = result.series;
      _adding = false;
    });
    _snack(result.linked
        ? 'Already in your library — linked this source to “${result.series.title}”'
        : '${result.series.title} added to library');
  }

  Future<void> _editLatestChapter() async {
    final s = _series;
    if (s == null) return;
    final controller = TextEditingController(text: s.lastKnownChapter);

    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Update latest chapter'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Chapter number'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );

    if (result != null && result.isNotEmpty) {
      setState(() {
        s.lastKnownChapter = normalizeChapter(result);
        s.save();
      });
    }
  }

  Future<void> _checkForUpdate() async {
    final s = _series;
    if (s == null) return;
    if (s.sourceSite.isEmpty) {
      _snack('This series has no source site configured for auto-check');
      return;
    }

    setState(() => _checkingUpdate = true);
    final latest = await ScraperService.fetchLatestChapter(
      url: s.sourceUrl,
      sourceSite: s.sourceSite,
    );
    if (!mounted) return;
    setState(() => _checkingUpdate = false);

    if (latest == null) {
      _snack('Could not check for updates — site may be unreachable');
      return;
    }

    final normalized = normalizeChapter(latest);
    setState(() {
      s.lastKnownChapter = normalized;
      if (s.lastReadChapter.isNotEmpty) {
        s.lastReadChapter = normalizeChapter(s.lastReadChapter);
      }
      s.save();
    });
    _snack('Latest chapter: $normalized');
  }

  void _markAsRead() {
    final s = _series;
    if (s == null) return;
    setState(() {
      s.lastReadChapter = s.lastKnownChapter;
      s.lastReadAt = DateTime.now().millisecondsSinceEpoch;
      s.save();
    });
  }

  Future<void> _goToEditScreen() async {
    final s = _series;
    if (s == null) return;
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => AddSeriesScreen(existingSeries: s)),
    );
    if (mounted) setState(() {});
  }

  Future<void> _confirmDelete() async {
    final s = _series;
    if (s == null) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete series?'),
        content: Text('This will remove "${s.title}" from your library. This can\'t be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await s.delete();
      _wasDeleted = true;
      if (mounted) Navigator.pop(context);
    }
  }

  // ---------- UI pieces ----------

  Widget _smallChip(String label) => Chip(
        label: Text(label, style: const TextStyle(fontSize: 11)),
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      );

  Widget _buildDescription(ColorScheme cs) {
    if (_description.isEmpty) return const SizedBox.shrink();

    final cleaned = _description
        .replaceAll(RegExp(r'<[^>]*>'), ' ')
        .replaceAll(RegExp(r'[ \t]+'), ' ')
        .trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          cleaned,
          maxLines: _descExpanded ? null : 4,
          overflow: _descExpanded ? TextOverflow.visible : TextOverflow.ellipsis,
          style: TextStyle(color: cs.onSurfaceVariant, height: 1.4),
        ),
        if (cleaned.length > 200)
          TextButton(
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: () => setState(() => _descExpanded = !_descExpanded),
            child: Text(_descExpanded ? 'Show less' : 'Show more'),
          ),
      ],
    );
  }

  Widget _buildProgress(Series s, ColorScheme cs) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                s.lastKnownChapter.isNotEmpty
                    ? 'Latest chapter: ${s.lastKnownChapter}'
                    : 'Latest chapter: not set',
              ),
            ),
            TextButton(onPressed: _editLatestChapter, child: const Text('Edit')),
          ],
        ),
        Text(
          s.lastReadChapter.isNotEmpty
              ? 'You\'ve read up to: ${s.lastReadChapter}'
              : 'You haven\'t marked any chapter as read',
          style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13),
        ),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: _checkingUpdate ? null : _checkForUpdate,
            icon: _checkingUpdate
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh),
            label: Text(_checkingUpdate ? 'Checking...' : 'Check for update'),
          ),
        ),
        if (s.hasUpdate) ...[
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _markAsRead,
              icon: const Icon(Icons.check),
              label: const Text('Mark as read'),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildActions(Series? s) {
    return Row(
      children: [
        Expanded(
          child: FilledButton.icon(
            onPressed: _opening ? null : _readPressed,
            icon: _opening
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.open_in_new),
            label: Text(_readLabel(), overflow: TextOverflow.ellipsis),
          ),
        ),
        const SizedBox(width: 8),
        if (s == null)
          OutlinedButton.icon(
            onPressed: _adding ? null : _addToLibrary,
            icon: _adding
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.add),
            label: const Text('Add'),
          )
        else ...[
          IconButton(
            tooltip: s.isFavourite ? 'Remove from favourites' : 'Add to favourites',
            icon: Icon(
              s.isFavourite ? Icons.favorite : Icons.favorite_border,
              color: s.isFavourite ? Colors.redAccent : null,
            ),
            onPressed: () => setState(() {
              s.isFavourite = !s.isFavourite;
              s.save();
            }),
          ),
          IconButton(
            tooltip: s.isFollowing ? 'Stop new-chapter alerts' : 'Get new-chapter alerts',
            icon: Icon(s.isFollowing ? Icons.notifications_active : Icons.notifications_none),
            onPressed: () => setState(() {
              s.isFollowing = !s.isFollowing;
              s.save();
            }),
          ),
        ],
      ],
    );
  }

  Widget _buildHeader(ColorScheme cs) {
    final s = _series;
    final siteNames = <String>[];
    for (final src in _sources) {
      final n = _siteName(src.site);
      if (!siteNames.contains(n)) siteNames.add(n);
    }
    final typeLabel = s != null ? s.category : _titleCase(_entry?.type ?? '');

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: CoverImage(
              url: _coverUrl,
              sourceSite: _coverSite,
              width: 160,
              height: 230,
              radius: 12,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            _title,
            style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 0,
            children: [
              if (typeLabel.isNotEmpty) _smallChip(typeLabel),
              if (_status.isNotEmpty) _smallChip(_titleCase(_status)),
              for (final g in _genres.take(8)) _smallChip(g),
            ],
          ),
          const SizedBox(height: 8),
          _buildDescription(cs),
          const SizedBox(height: 4),
          Text(
            'Available on: ${siteNames.join(', ')}',
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          if (s != null) ...[
            _buildProgress(s, cs),
            const SizedBox(height: 12),
          ],
          _buildActions(s),
        ],
      ),
    );
  }

  Widget _langChip(ChapterGroup g, ChapterVersion v, {required bool showSource}) {
    final code = v.language.toUpperCase();
    return Tooltip(
      message: '${languageName(v.language)} · ${v.sourceName}',
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: () => _openChapter(g, v),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            border: Border.all(color: Theme.of(context).colorScheme.outline),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            showSource ? '$code · ${v.sourceName}' : code,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
          ),
        ),
      ),
    );
  }

  Widget _buildChapterRow(ChapterGroup g, ColorScheme cs) {
    final versions = _versionsOf(g);
    final readValue = _readValue;
    final isRead = readValue != null && g.value != null && g.value! <= readValue;

    final langCount = <String, int>{};
    for (final v in versions) {
      langCount[v.language] = (langCount[v.language] ?? 0) + 1;
    }

    return Column(
      children: [
        InkWell(
          onTap: versions.isEmpty ? null : () => _openChapter(g, versions.first),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          if (isRead) ...[
                            Icon(Icons.check, size: 14, color: cs.primary),
                            const SizedBox(width: 4),
                          ],
                          Text(
                            g.label,
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: isRead ? cs.onSurfaceVariant : null,
                            ),
                          ),
                        ],
                      ),
                      if (g.title.isNotEmpty)
                        Text(
                          g.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: MediaQuery.of(context).size.width * 0.5,
                  ),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    alignment: WrapAlignment.end,
                    children: [
                      for (final v in versions)
                        _langChip(g, v, showSource: (langCount[v.language] ?? 0) > 1),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const Divider(height: 1),
      ],
    );
  }

  Widget _buildChapterHeader(int visibleCount) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  _loadingChapters ? 'Chapters' : 'Chapters ($visibleCount)',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              IconButton(
                icon: const Icon(Icons.refresh),
                tooltip: 'Reload chapters',
                onPressed: _loadingChapters ? null : _loadChapters,
              ),
            ],
          ),
          if (_languages.length > 1)
            SizedBox(
              height: 40,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: const Text('All'),
                      selected: _langFilter == null,
                      onSelected: (_) => setState(() => _langFilter = null),
                    ),
                  ),
                  for (final l in _languages)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Tooltip(
                        message: languageName(l),
                        child: ChoiceChip(
                          label: Text(l.toUpperCase()),
                          selected: _langFilter == l,
                          onSelected: (_) => setState(() => _langFilter = l),
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildChaptersEmpty(ColorScheme cs) {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        children: [
          Text(
            'No chapter list is available from these sources yet.',
            textAlign: TextAlign.center,
            style: TextStyle(color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: () => _openUrl(_sources.first.url),
            icon: const Icon(Icons.open_in_new, size: 16),
            label: const Text('Open series page'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_wasDeleted) return const SizedBox.shrink();

    final cs = Theme.of(context).colorScheme;
    final visible = _chapters
        .where((g) => _langFilter == null || g.versions.any((v) => v.language == _langFilter))
        .toList();

    return Scaffold(
      appBar: AppBar(
        title: Text(_title, overflow: TextOverflow.ellipsis),
        actions: _series == null
            ? null
            : [
                IconButton(
                  icon: const Icon(Icons.edit_outlined),
                  tooltip: 'Edit series',
                  onPressed: _goToEditScreen,
                ),
                IconButton(
                  icon: const Icon(Icons.delete_outline),
                  tooltip: 'Delete series',
                  onPressed: _confirmDelete,
                ),
              ],
      ),
      body: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(child: _buildHeader(cs)),
          SliverToBoxAdapter(child: _buildChapterHeader(visible.length)),
          if (_loadingChapters)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: CircularProgressIndicator()),
              ),
            )
          else if (visible.isEmpty)
            SliverToBoxAdapter(child: _buildChaptersEmpty(cs))
          else
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverList(
                delegate: SliverChildBuilderDelegate(
                  (context, i) => _buildChapterRow(visible[i], cs),
                  childCount: visible.length,
                ),
              ),
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 32)),
        ],
      ),
    );
  }
}