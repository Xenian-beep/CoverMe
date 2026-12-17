import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:workmanager/workmanager.dart';

import 'background_tasks.dart';
import 'catalog/catalog_grower.dart';
import 'catalog/catalog_store.dart';
import 'models/series.dart';
import 'screens/main_screen.dart';
import 'screens/splash_screen.dart';
import 'services/notification_service.dart';
import 'services/scraper_service.dart';
import 'services/update_checker_service.dart';
import 'theme/app_theme.dart';

final ValueNotifier<ThemeMode> themeModeNotifier = ValueNotifier(ThemeMode.system);

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Hive.initFlutter();
  Hive.registerAdapter(SeriesAdapter());
  await Hive.openBox<Series>('seriesBox');
  await Hive.openBox('configBox');

  // Any add / edit / delete / favourite in the library refreshes every tab.
  Hive.box<Series>('seriesBox').watch().listen((_) {
    UpdateCheckerService.libraryChanged.value++;
  });

  runApp(const CoverMeApp());
}

// Everything the app does when it opens, run behind the splash screen (see SplashGate). Each step is on its own, so one failing doesn't stop the rest.
Future<void> _startUp() async {
  // The screens need the site rules (this waits for the network, up to 8 seconds, then falls back to the saved copy).
  try {
    await ScraperService.initRules();
  } catch (_) {}

  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    try {
      await NotificationService.init();
    } catch (_) {}

    // Not awaited: the permission dialog must not hold up the splash. Asked even if the set-up above failed, because without it Android 13+ shows nothing.
    unawaited(NotificationService.requestPermission().catchError((_) {}));

    // The hourly check is registered on its own: it must not depend on notifications having been set up.
    try {
      await Workmanager().initialize(callbackDispatcher);
      await Workmanager().registerPeriodicTask(
        'chapter-update-check',
        updateCheckTask,
        frequency: const Duration(hours: 1),
        constraints: Constraints(networkType: NetworkType.connected),
      );
    } catch (_) {}
  }

  // Opens the catalogue and starts reading the newest pages of every site now, rather than when Discover is first built.
  try {
    await CatalogStore.instance.init();
    CatalogGrower.instance.start();
  } catch (_) {}
}

class CoverMeApp extends StatelessWidget {
  const CoverMeApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: themeModeNotifier,
      builder: (context, mode, _) {
        return MaterialApp(
          title: 'CoverMe',
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          themeMode: mode,
          home: const SplashGate(
            boot: _startUp,
            child: MainScreen(),
          ),
        );
      },
    );
  }
}