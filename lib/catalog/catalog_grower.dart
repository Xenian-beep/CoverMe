import 'dart:async';
import 'package:flutter/widgets.dart';

import 'catalog_enricher.dart';
import 'catalog_inbox.dart';
import 'enrich_handoff.dart';
import 'catalog_store.dart';
import 'catalog_sync.dart';
import 'source_finder.dart';

// Keeps the catalogue current while the app is open. The moment it starts, then every few minutes and whenever the app comes back to the foreground, it reads the newest pages of every site, so Discover's first page is always the latest releases. In between it crawls one deeper page per site at a time, fills in genres/status/type (the series on screen first) and re-checks other sites for new sources. None of this moves anything on Discover by itself: the screen picks up the new order when the user refreshes or changes page. Pauses when the app goes to the background.
class CatalogGrower with WidgetsBindingObserver {
  CatalogGrower._();
  static final CatalogGrower instance = CatalogGrower._();

  // Tuning: how often the newest pages are re-read, and how far one app session may crawl.
  static const Duration _latestEvery = Duration(minutes: 10);
  static const Duration _resumeAfter = Duration(minutes: 2);
  static const int _maxRounds = 80; // deep pages per site per session
  static const int _giveUpAfterEmptyRounds = 3; // offline / nothing left to do
  static const int _sourceChecksPerRound = 3;
  static const Duration _pause = Duration(milliseconds: 1500);

  // Short text for the Discover screen. Empty means idle.
  final ValueNotifier<String> status = ValueNotifier('');

  // Turns true once, when the first read of every site's newest pages after start-up is over (or couldn't be done, e.g. offline). Discover shows its first page when this happens.
  final ValueNotifier<bool> latestReady = ValueNotifier(false);

  bool _started = false;
  bool _foreground = true;
  bool _looping = false;
  bool _latestRunning = false;
  int _rounds = 0;
  int _emptyRounds = 0;
  DateTime _lastLatest = DateTime.fromMillisecondsSinceEpoch(0);
  List<String> _visible = const [];

  // Safe to call more than once; only the first call does anything.
  void start() {
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    // Runs for the whole app session, so nothing needs to hold on to it.
    Timer.periodic(_latestEvery, (_) => syncLatest());
    _boot();
  }

  // Whatever the background task fetched and looked up while the app was closed is merged first, then the newest pages are read live.
  Future<void> _boot() async {
    await _drainBackground();
    try {
      await syncLatest();
    } finally {
      latestReady.value = true;
    }
    _wake();
  }

  Future<void> _drainBackground() async {
    try {
      await CatalogInbox.drain();
      await EnrichHandoff.drain();
    } catch (_) {
      // A bad file from the background task must never stop the app.
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground) {
      _emptyRounds = 0;
      _drainBackground().then((_) {
        if (DateTime.now().difference(_lastLatest) > _resumeAfter) syncLatest();
        _wake();
      });
    } else {
      // Leave the entries that still need details for the background task.
      EnrichHandoff.writeQueue();
    }
  }

  // The series on the current page get their details looked up first.
  void setVisible(List<String> ids) => _visible = ids;

  // Re-reads the newest pages of every site. Waits for a crawl in progress, and does nothing if another read of the newest pages is already running.
  Future<void> syncLatest() async {
    if (_latestRunning || !_foreground) return;
    _latestRunning = true;
    status.value = 'Checking for new releases…';
    try {
      await CatalogStore.instance.init();
      while (CatalogSync.instance.running) {
        await Future.delayed(const Duration(milliseconds: 300));
      }
      await CatalogSync.instance.run(freshPages: 2, deepPages: 0);
      _lastLatest = DateTime.now();
    } finally {
      _latestRunning = false;
      status.value = '';
    }
  }

  // Pull-to-refresh and the refresh button: finish any read in progress, then read the newest pages again.
  Future<void> refreshNow() async {
    while (_latestRunning) {
      await Future.delayed(const Duration(milliseconds: 300));
    }
    await syncLatest();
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

      while (_foreground &&
          _rounds < _maxRounds &&
          _emptyRounds < _giveUpAfterEmptyRounds) {
        // The newest pages come first; never start a deeper page while they are being read.
        while (_foreground && (_latestRunning || CatalogSync.instance.running)) {
          await Future.delayed(const Duration(milliseconds: 300));
        }
        if (!_foreground) break;

        status.value = 'Finding more series…';
        final sync = await CatalogSync.instance.run(freshPages: 0, deepPages: 1);
        _rounds++;

        status.value = 'Filling in details…';
        final enrich = await CatalogEnricher.instance.run(
          limit: 8,
          siteLimit: 3,
          searchLimit: 2,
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
      if (!_latestRunning) status.value = '';
      _looping = false;
      // The app may be killed without a pause event: keep the queue current.
      if (_foreground) EnrichHandoff.writeQueue();
    }
  }
}