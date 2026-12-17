import 'package:hive_flutter/hive_flutter.dart';
import 'package:workmanager/workmanager.dart';
import 'catalog/catalog_inbox.dart';
import 'catalog/enrich_handoff.dart';
import 'models/series.dart';
import 'services/notification_service.dart';
import 'services/scraper_config_service.dart';
import 'services/update_checker_service.dart';

const String updateCheckTask = 'chapterUpdateCheck';

// Android stops a background task after roughly ten minutes. New chapters come first; whatever time is left goes to the catalogue, and nothing new is started after this.
const Duration _backgroundBudget = Duration(minutes: 7);

/// Runs in a separate isolate, so it sets up its own Hive + notifications.
@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    final deadline = DateTime.now().add(_backgroundBudget);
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

      // If notifications can't be set up, the chapter check and the catalogue work still run.
      try {
        await NotificationService.init();
      } catch (_) {}
      await UpdateCheckerService.backgroundCheck(
        seriesBox.values.toList(),
        notifBox,
      );

      // The catalogue work below only writes files next to the Hive boxes; the app merges them when it opens. Each step is on its own, so one failing doesn't cost the others.
      if (DateTime.now().isBefore(deadline)) {
        try {
          await CatalogInbox.collect();
        } catch (_) {}
      }
      if (DateTime.now().isBefore(deadline)) {
        try {
          await EnrichHandoff.runBackground(deadline: deadline);
        } catch (_) {}
      }
      await Hive.close();
    } catch (_) {
      // Skip this run; the next scheduled run tries again.
    }
    return true;
  });
}