import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:workmanager/workmanager.dart';
import 'background_tasks.dart';
import 'models/series.dart';
import 'screens/main_screen.dart';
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

  await ScraperService.initRules();

  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    await NotificationService.init();
    await NotificationService.requestPermission();

    await Workmanager().initialize(callbackDispatcher);
    await Workmanager().registerPeriodicTask(
      'chapter-update-check',
      updateCheckTask,
      frequency: const Duration(hours: 1),
      constraints: Constraints(networkType: NetworkType.connected),
    );
    await Workmanager().registerOneOffTask('enrich-test', updateCheckTask,
    initialDelay: const Duration(minutes: 1));

    // For testing, uncomment to run one background check right away
    // instead of waiting for the interval:
    // await Workmanager().registerOneOffTask('chapter-update-test', updateCheckTask);
  }

  runApp(const MangaTrackerApp());
}

class MangaTrackerApp extends StatelessWidget {
  const MangaTrackerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: themeModeNotifier,
      builder: (context, mode, _) {
        return MaterialApp(
          title: 'Manga Tracker',
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          themeMode: mode,
          home: const MainScreen(),
        );
      },
    );
  }
}