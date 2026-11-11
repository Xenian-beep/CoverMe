import 'package:hive_flutter/hive_flutter.dart';
import 'package:workmanager/workmanager.dart';
import 'models/series.dart';
import 'services/notification_service.dart';
import 'services/scraper_config_service.dart';
import 'services/update_checker_service.dart';

const String updateCheckTask = 'chapterUpdateCheck';

/// Runs in a separate isolate, so it sets up its own Hive + notifications.
@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    try {
      await Hive.initFlutter();
      if (!Hive.isAdapterRegistered(0)) {
        Hive.registerAdapter(SeriesAdapter());
      }

      final seriesBox = await Hive.openBox<Series>('seriesBox');
      await Hive.openBox('configBox');
      final notifBox = await Hive.openBox('notifBox');

      // Never write to boxes the main isolate also uses.
      ScraperConfigService.writeCache = false;

      await NotificationService.init();
      await UpdateCheckerService.backgroundCheck(
        seriesBox.values.toList(),
        notifBox,
      );
      await Hive.close();
    } catch (_) {
      // Skip this run; the next scheduled run tries again.
    }
    return true;
  });
}