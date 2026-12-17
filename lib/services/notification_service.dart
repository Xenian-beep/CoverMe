import 'package:flutter/material.dart' show Color;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

class NotificationService {
  static final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  static bool _ready = false;

  // The icon names tried, best first: the dedicated status-bar icon, then the launcher icon under the name flutter_launcher_icons gives it when pubspec says `android: "launcher_icon"`, then the plain Flutter name.
  static const List<String> _candidates = [
    '@drawable/ic_notification',
    '@mipmap/launcher_icon',
    '@mipmap/ic_launcher',
  ];

  // The icon in use, e.g. "@drawable/ic_notification" (null before init). Handy for checking which one a build picked up.
  static String? iconInUse;

  // Set only when the dedicated icon is in use; otherwise Android's default from init applies.
  static String? _smallIcon;

  static Future<void> init() async {
    if (_ready) return;

    Object? lastError;
    for (final icon in _candidates) {
      try {
        // The status bar shows only the outline of this icon (white on transparent), so the first choice is a dedicated drawable (android/app/src/main/res/drawable-*/ic_notification.png) and not the coloured launcher icon. Android refuses to set up notifications for an icon that isn't in the build, hence the fallbacks.
        await _plugin.initialize(
          settings: InitializationSettings(
            android: AndroidInitializationSettings(icon),
          ),
        );
        iconInUse = icon;
        _smallIcon = icon == _candidates.first ? 'ic_notification' : null;
        _ready = true;
        return;
      } catch (e) {
        lastError = e;
      }
    }
    throw lastError ?? StateError('No notification icon could be set up');
  }

  // Android 13+ : asks for notification permission at runtime.
  static Future<void> requestPermission() async {
    await _plugin
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.requestNotificationsPermission();
  }

  // A full-colour picture of the app (res/drawable-nodpi/ic_notification_large.png). Some phones (Xiaomi/HyperOS) ignore the status-bar icon and draw the app's launcher icon on the left of a notification, unless the notification carries a picture of its own; on other phones it shows on the right.
  static const DrawableResourceAndroidBitmap _largeIcon =
      DrawableResourceAndroidBitmap('ic_notification_large');

  static NotificationDetails _details({required bool withPicture}) =>
      NotificationDetails(
        android: AndroidNotificationDetails(
          'new_chapters',
          'New chapters',
          channelDescription:
              'Alerts when a followed or favourite series gets a new chapter',
          importance: Importance.high,
          priority: Priority.high,
          icon: _smallIcon,
          largeIcon: withPicture ? _largeIcon : null,
          color: const Color(0xFF6750A4), // the app's accent, behind the icon in the shade
        ),
      );

  static Future<void> showNewChapter({
    required int id,
    required String title,
    required String chapter,
  }) async {
    final body = 'Chapter $chapter is out';
    try {
      await _plugin.show(
        id: id,
        title: title,
        body: body,
        notificationDetails: _details(withPicture: true),
      );
    } catch (_) {
      // The picture isn't in this build: show the notification without it rather than not at all.
      await _plugin.show(
        id: id,
        title: title,
        body: body,
        notificationDetails: _details(withPicture: false),
      );
    }
  }
}
