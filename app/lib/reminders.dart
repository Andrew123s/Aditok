import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_10y.dart';
import 'package:timezone/timezone.dart';

/// One notification a day at a time the learner chose. The phone shows it by itself, so nothing
/// has to be sent from anywhere.
class Reminders {
  Reminders(this._zone);

  /// The time zone of this device.
  final Future<String?> Function() _zone;
  final _notes = FlutterLocalNotificationsPlugin();
  bool _open = false;

  static bool get possible => !kIsWeb && Platform.isAndroid;

  Future<void> _start() async {
    if (_open) return;
    initializeTimeZones();
    await _notes.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      ),
    );
    _open = true;
  }

  /// False when the learner has not allowed notifications.
  Future<bool> daily(int hour, String language) async {
    try {
      await _start();
      final android = _notes
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      if (!(await android?.requestNotificationsPermission() ?? false)) return false;
      final place = getLocation(await _zone() ?? 'UTC'), now = TZDateTime.now(place);
      var first = TZDateTime(place, now.year, now.month, now.day, hour);
      if (!first.isAfter(now)) first = first.add(const Duration(days: 1));
      await _notes.zonedSchedule(
        id: 1,
        title: 'Time for $language',
        body: 'Five minutes are enough.',
        scheduledDate: first,
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails('daily', 'Daily reminder'),
        ),
        // Some minutes later is fine, and it needs no special permission.
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        matchDateTimeComponents: DateTimeComponents.time,
      );
      return true;
    } on PlatformException catch (error) {
      debugPrint('$error');
      return false;
    }
  }

  Future<void> off() async {
    await _start();
    await _notes.cancelAll();
  }
}
