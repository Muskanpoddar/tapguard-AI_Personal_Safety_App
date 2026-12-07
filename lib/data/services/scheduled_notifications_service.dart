// lib/data/services/scheduled_notifications_service.dart
//
// Wraps `flutter_local_notifications` for the Safety Timer Scheduled
// Check-in flow. The user picks a future wall-clock time on the
// Safety Timer setup screen, we schedule a local notification that
// fires at that time even when the app is backgrounded or killed.
//
// Why a singleton (mirrors NotificationService / OfflineSosDispatcher):
// the active screen needs to cancel the pending notification when
// the user confirms safe or the prompt expires. A shared instance
// gives that cancel path a stable handle.
//
// Why not WorkManager: the package already covers the common case
// (notification fires within hours of schedule, process may or may
// not be alive) via the OS alarm subsystem. WorkManager is the v2
// upgrade if the user reports missed alarms after long device idle.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

class ScheduledNotificationsService {
  ScheduledNotificationsService._();
  static final ScheduledNotificationsService _i = ScheduledNotificationsService._();
  factory ScheduledNotificationsService() => _i;

  static const String _channelId = 'tapguard_checkin_pings';
  static const String _channelName = 'Safety Timer check-ins';
  static const String _channelDescription =
      'Scheduled Check-in pings from your own Safety Timer.';

  /// Tap payload key the active screen reads to know which session
  /// to open. Value is the Firestore session id.
  static const String payloadType = 'scheduled_checkin_ping';

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  bool _initialized = false;

  /// Set by [initialize] so the same handler the cold-start tap
  /// uses is also used for runtime taps on the notification.
  void Function(String sessionId)? _onTap;

  /// Register the plugin + Android channel. Safe to call more than
  /// once; subsequent calls are no-ops.
  Future<void> initialize({
    required void Function(String sessionId) onTap,
  }) async {
    _onTap = onTap;
    if (_initialized) return;
    _initialized = true;

    // tz database is required for zonedSchedule. The plugin will
    // throw a confusing error on first call without it.
    tz_data.initializeTimeZones();
    // Best-effort local-tz detection. Falls back to UTC if the
    // platform can't resolve it — the alarm still fires, just at
    // the wrong absolute time. Acceptable for v1.
    try {
      final localName = DateTime.now().timeZoneName;
      tz.setLocalLocation(tz.getLocation(_mapTzName(localName)));
    } catch (_) {
      // ignore: tz fallback to UTC
    }

    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
    const initSettings = InitializationSettings(android: androidInit);
    await _plugin.initialize(
      initSettings,
      onDidReceiveNotificationResponse: (response) {
        final payload = response.payload;
        if (payload == null || payload.isEmpty) return;
        // Payload format: `<type>|<sessionId>` so future notification
        // types can reuse the same channel without breaking this
        // handler. Today only `scheduled_checkin_ping` exists.
        final parts = payload.split('|');
        if (parts.length != 2 || parts[0] != payloadType) return;
        _onTap?.call(parts[1]);
      },
    );

    // Pre-create the Android channel so the first scheduled
    // notification doesn't show the OS-default priority/sound.
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    if (android != null) {
      await android.createNotificationChannel(
        const AndroidNotificationChannel(
          _channelId,
          _channelName,
          description: _channelDescription,
          importance: Importance.high,
        ),
      );
    }
  }

  /// Map common abbreviations (PST/EST/etc.) to tz database names.
  /// Falls back to UTC on miss. Only the names Flutter's DateTime
  /// surfaces on Android are common enough to matter here.
  String _mapTzName(String name) {
    switch (name) {
      case 'PST':
      case 'PDT':
        return 'America/Los_Angeles';
      case 'EST':
      case 'EDT':
        return 'America/New_York';
      case 'CST':
      case 'CDT':
        return 'America/Chicago';
      case 'MST':
      case 'MDT':
        return 'America/Denver';
      case 'UTC':
        return 'UTC';
      case 'BST':
        return 'Europe/London';
      case 'CET':
      case 'CEST':
        return 'Europe/Paris';
      case 'IST':
        return 'Asia/Kolkata';
      case 'JST':
        return 'Asia/Tokyo';
      case 'AEST':
      case 'AEDT':
        return 'Australia/Sydney';
      default:
        // Try treating the abbreviation as a tz name directly.
        try {
          tz.getLocation(name);
          return name;
        } catch (_) {
          return 'UTC';
        }
    }
  }

  /// Stable notification id from sessionId. 32-bit hash so the
  /// Android alarm manager doesn't choke on arbitrarily-long keys.
  @visibleForTesting
  int idFor(String sessionId) => sessionId.hashCode & 0x7fffffff;

  /// Schedule a "Scheduled Check-in" notification at [fireAt].
  /// Replaces any existing notification for the same session.
  Future<void> scheduleCheckIn({
    required String sessionId,
    required DateTime fireAt,
    required String ownerName,
  }) async {
    final id = idFor(sessionId);
    await _plugin.cancel(id);

    final tzFireAt = tz.TZDateTime.from(fireAt, tz.local);
    final now = tz.TZDateTime.now(tz.local);
    if (!tzFireAt.isAfter(now)) {
      // Defensive: caller should have clamped the time. Don't
      // schedule in the past — flutter_local_notifications throws
      // on that case.
      debugPrint(
        '[ScheduledNotificationsService] scheduleCheckIn: fireAt in the past, skipping',
      );
      return;
    }

    await _plugin.zonedSchedule(
      id,
      'Safety Timer check-in',
      'It\'s time to confirm you\'re safe. Tap to respond.',
      tzFireAt,
      const NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          _channelName,
          channelDescription: _channelDescription,
          importance: Importance.high,
          priority: Priority.high,
          category: AndroidNotificationCategory.alarm,
        ),
      ),
      // iOS-only fallback for date interpretation. Android ignores
      // this value — the package documents the parameter as required
      // even when only targeting Android, so we pass the version
      // that matches our absolute-time semantics.
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
      // Absolute time-of-day — not a recurring schedule.
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      payload: '$payloadType|$sessionId',
    );
  }

  /// Cancel a scheduled notification (e.g. user confirmed safe
  /// early or cancelled the check-in).
  Future<void> cancel(String sessionId) async {
    await _plugin.cancel(idFor(sessionId));
  }

  /// All currently-scheduled notifications. For diagnostics only.
  Future<List<PendingNotificationRequest>> pending() =>
      _plugin.pendingNotificationRequests();
}
