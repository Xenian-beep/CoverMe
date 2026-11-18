import 'package:flutter/widgets.dart';

import 'catalog_enricher.dart';
import 'catalog_store.dart';
import 'catalog_sync.dart';
import 'source_finder.dart';

// Keeps the catalogue growing while the app is open: newest pages first, then one deeper page per site at a time, filling in genres/status/type for what's on screen before the rest, and re-checking other sites for new sources of series that haven't been checked in 4-7 days. Pauses when the app goes to the background.
class CatalogGrower with WidgetsBindingObserver {
  CatalogGrower._();
  static final CatalogGrower instance = CatalogGrower._();

  // Tuning: how far one app session may crawl and how gently.
  static const int _maxRounds = 80; // deep pages per site per session
  static const int _giveUpAfterEmptyRounds = 3; // offline / nothing left to do
  static const int _sourceChecksPerRound = 3;
  static const Duration _pause = Duration(milliseconds: 1500);

  // Short text for the Discover screen. Empty means idle.
  final ValueNotifier<String> status = ValueNotifier('');

  bool _started = false;
  bool _foreground = true;
  bool _looping = false;
  int _rounds = 0;
  int _emptyRounds = 0;
  List<String> _visible = const [];

  // Safe to call more than once; only the first call does anything.
  void start() {
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    _wake();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground) {
      _emptyRounds = 0;
      _wake();
    }
  }

  // The series on the current page get their details looked up first.
  void setVisible(List<String> ids) => _visible = ids;

  // Re-reads the newest pages right now (pull-to-refresh and the refresh button).
  Future<void> refreshNow() async {
    status.value = 'Checking for new series…';
    try {
      while (CatalogSync.instance.running) {
        await Future.delayed(const Duration(milliseconds: 300));
      }
      await CatalogSync.instance.run(freshPages: 2, deepPages: 0);
    } finally {
      status.value = '';
    }
    _emptyRounds = 0;
    _wake();
  }

  void _wake() {
    if (_looping || !_started || !_foreground) return;
    _loop();
  }

  Future<void> _loop() async {
    _looping = true;
    try {
      await CatalogStore.instance.init();
      var first = true;

      while (_foreground &&
          _rounds < _maxRounds &&
          _emptyRounds < _giveUpAfterEmptyRounds) {
        status.value = 'Finding more series…';
        final sync = await CatalogSync.instance.run(
          freshPages: first ? 2 : 0,
          deepPages: 1,
        );
        first = false;
        _rounds++;

        status.value = 'Filling in details…';
        final enrich = await CatalogEnricher.instance.run(
          limit: 8,
          siteLimit: 3,
          priorityIds: _visible,
        );

        // A few series per round whose sources are due for another look; nothing is removed when no new source turns up.
        final store = CatalogStore.instance;
        final due = store.dueForSourceCheck(
          limit: _sourceChecksPerRound,
          priorityIds: _visible,
        );
        if (due.isNotEmpty) status.value = 'Looking for new sources…';
        for (final e in due) {
          if (!_foreground) break;
          if (store.get(e.id) == null) continue; // merged away by an earlier check
          await SourceFinder.check(e);
        }
        if (due.isNotEmpty) await store.flush();

        final idle = sync.pagesFetched == 0 &&
            enrich.processed == 0 &&
            due.isEmpty;
        _emptyRounds = idle ? _emptyRounds + 1 : 0;
        await Future.delayed(_pause);
      }
    } finally {
      status.value = '';
      _looping = false;
    }
  }
}