import 'package:flutter/material.dart';

import 'catalog_enricher.dart';
import 'catalog_entry.dart';
import 'catalog_store.dart';
import 'catalog_sync.dart';
import 'taxonomy.dart';

class CatalogSyncCard extends StatefulWidget {
  const CatalogSyncCard({super.key});

  @override
  State<CatalogSyncCard> createState() => _CatalogSyncCardState();
}

class _CatalogSyncCardState extends State<CatalogSyncCard> {
  final _search = TextEditingController();
  String _progress = '';
  String _result = '';
  List<String> _hits = [];
  bool _busy = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _sync() async {
    setState(() {
      _busy = true;
      _result = '';
    });
    final r = await CatalogSync.instance.run(
      onProgress: (m) {
        if (mounted) setState(() => _progress = m);
      },
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _progress = '';
      _result = '${r.pagesFetched} pages, ${r.itemsSeen} items, '
          '${r.added} new'
          '${r.failedSites.isEmpty ? '' : '\nNo data from: ${r.failedSites.join(', ')}'}';
    });
  }

  Future<void> _enrich() async {
    setState(() {
      _busy = true;
      _result = '';
    });
    final r = await CatalogEnricher.instance.run(
      limit: 40,
      onProgress: (m) {
        if (mounted) setState(() => _progress = m);
      },
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _progress = '';
      _result = '${r.processed} looked at: MangaDex ${r.viaMangaDex}, '
          'AniList ${r.viaAniList}, site pages ${r.viaSitePage}, '
          'title search ${r.viaTitleSearch}\n'
          '${r.merged} duplicates merged, ${r.unmatched} unmatched';
    });
  }

  void _runSearch(String text) {
    final store = CatalogStore.instance;
    final ids = store.query(CatalogQuery(text: text));
    final page = store.pageOf(ids, 1, size: 5);
    setState(() {
      _hits = [
        '${ids.length} match',
        for (final e in page.items)
          '${e.title}  [${e.sources.map((s) => s.site).join('+')}]'
              '${e.genres.isEmpty ? '' : '  ${e.genres.map(Taxonomy.genreLabel).join(', ')}'}',
      ];
    });
  }

  @override
  Widget build(BuildContext context) {
    final store = CatalogStore.instance;
    return ValueListenableBuilder<int>(
      valueListenable: store.changes,
      builder: (context, _, _) {
        final s = store.stats();
        return Card(
          margin: const EdgeInsets.all(12),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Catalogue: ${s.total} series',
                    style: Theme.of(context).textTheme.titleMedium),
                Text('genres ${s.withGenres} · status ${s.withStatus} · '
                    'type ${s.withType}'),
                Text(s.bySite.entries
                    .map((e) => '${e.key} ${e.value}')
                    .join(' · ')),
                Text('waiting for enrichment: ${store.all.where((e) => e.enrichState == CatalogEntry.pending).length}'),
                const SizedBox(height: 8),
                Row(children: [
                  FilledButton(
                    onPressed: _busy ? null : _sync,
                    child: const Text('Sync'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.tonal(
                    onPressed: _busy ? null : _enrich,
                    child: const Text('Enrich'),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(_busy ? _progress : _result,
                        style: Theme.of(context).textTheme.bodySmall),
                  ),
                ]),
                const SizedBox(height: 8),
                TextField(
                  controller: _search,
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: 'Test search the catalogue',
                    prefixIcon: Icon(Icons.search),
                  ),
                  onChanged: _runSearch,
                ),
                for (final h in _hits)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(h, style: Theme.of(context).textTheme.bodySmall),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}