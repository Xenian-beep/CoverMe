import 'package:flutter_local_notifications/flutter_local_notifications.dart';

class NotificationService {
  static final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  static bool _ready = false;

  static Future<void> init() async {
    if (_ready) return;
    const androidSettings = AndroidInitializationSettings('@mipmap/ic_launcher');
    await _plugin.initialize(
      settings: const InitializationSettings(android: androidSettings),
    );
    _ready = true;
  }

  // Android 13+ : asks for notification permission at runtime.
  static Future<void> requestPermission() async {
    await _plugin
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.requestNotificationsPermission();
  }

  static Future<void> showNewChapter({
    required int id,
    required String title,
    required String chapter,
  }) async {
    const details = NotificationDetails(
      android: AndroidNotificationDetails(
        'new_chapters',
        'New chapters',
        channelDescription:
            'Alerts when a followed or favourite series gets a new chapter',
        importance: Importance.high,
        priority: Priority.high,
      ),
    );

    await _plugin.show(
      id: id,
      title: title,
      body: 'Chapter $chapter is out',
      notificationDetails: details,
    );
  }
}