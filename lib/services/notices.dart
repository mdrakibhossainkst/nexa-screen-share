import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;

import 'discovery.dart' show appVersion;
import 'store.dart';

class AdminNotice {
  final String id;
  final String title;
  final String body;
  final String type; // admin | report_resolved | update
  AdminNotice(this.id, this.title, this.body, this.type);
}

/// Admin notifications (shown once, then never again),
/// report-a-problem, and report-resolved notification to this device.
/// Client side talks to the Nexa Software Hub API; if the endpoint is not
/// live yet it fails silently and retries later.
class NoticeService extends ChangeNotifier {
  final AppStore store;
  NoticeService(this.store);

  static const _base = 'https://nexasoftwarehub.pages.dev';
  static const appSlug = 'screen-share';

  final _plugin = FlutterLocalNotificationsPlugin();
  bool _pluginReady = false;
  Timer? _timer;
  void Function(String payload)? onNotificationTap;
  final List<AdminNotice> pendingInApp = [];

  Future<void> init() async {
    const android = AndroidInitializationSettings('@mipmap/ic_launcher');
    const darwin = DarwinInitializationSettings();
    const linux = LinuxInitializationSettings(defaultActionName: 'Open');
    // Without Windows settings the plugin throws on Windows and every
    // notification (update included) silently never appears there.
    const windows = WindowsInitializationSettings(
      appName: 'Nexa Screen Share',
      appUserModelId: 'NexaSoftwareHub.NexaScreenShare',
      guid: '65015f5d-3812-4f0e-8a07-7300dabce278',
    );
    try {
      await _plugin.initialize(
        settings: const InitializationSettings(
            android: android,
            iOS: darwin,
            macOS: darwin,
            linux: linux,
            windows: windows),
        onDidReceiveNotificationResponse: (r) {
          if (r.payload != null) onNotificationTap?.call(r.payload!);
        },
      );
      _pluginReady = true;
      // Android 13+ notification permission
      await _plugin
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>()
          ?.requestNotificationsPermission();
    } catch (e) {
      debugPrint('notifications init failed: $e');
    }
    await poll();
    _timer = Timer.periodic(const Duration(minutes: 30), (_) => poll());
  }

  Future<void> showLocal(String title, String body, String payload) async {
    if (!_pluginReady) return;
    const details = NotificationDetails(
      android: AndroidNotificationDetails(
        'nexa_screen_share',
        'Nexa Screen Share',
        channelDescription: 'Updates and notices from Nexa Screen Share',
        importance: Importance.high,
        priority: Priority.high,
        icon: '@mipmap/ic_launcher',
      ),
      iOS: DarwinNotificationDetails(),
      macOS: DarwinNotificationDetails(),
      windows: WindowsNotificationDetails(),
    );
    try {
      await _plugin.show(
          id: payload.hashCode & 0x7fffffff,
          title: title,
          body: body,
          notificationDetails: details,
          payload: payload);
    } catch (_) {}
  }

  /// Poll admin notices + report-resolved for this device.
  /// Each notice is shown exactly once (id remembered on device).
  Future<void> poll() async {
    try {
      final uri = Uri.parse('$_base/api/announcements').replace(
          queryParameters: {
            'app': appSlug,
            'device': store.deviceId,
            'version': appVersion,
          });
      final res = await http.get(uri).timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) return;
      final j = jsonDecode(res.body);
      final list =
          (j is Map ? (j['announcements'] ?? j['notices'] ?? j['items']) : j)
                  as List? ??
              [];
      for (final item in list) {
        final m = Map<String, dynamic>.from(item as Map);
        final notice = AdminNotice(
          '${m['id']}',
          '${m['title'] ?? 'Nexa Screen Share'}',
          '${m['body'] ?? m['message'] ?? ''}',
          '${m['type'] ?? 'admin'}',
        );
        if (store.seenNoticeIds.contains(notice.id)) continue;
        await store.markNoticeSeen(notice.id);
        pendingInApp.add(notice);
        await showLocal(notice.title, notice.body, 'notice:${notice.id}');
        notifyListeners();
      }
    } catch (_) {
      // Hub endpoint may not be live for this app yet; stay silent.
    }
  }

  AdminNotice? takePending() {
    if (pendingInApp.isEmpty) return null;
    return pendingInApp.removeAt(0);
  }

  /// Report a problem to the Hub dashboard. Returns report id if given.
  Future<bool> reportProblem(String message, String contact) async {
    try {
      final res = await http
          .post(
            Uri.parse('$_base/api/report'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'source': 'screen-share-app',
              'app': appSlug,
              'appName': 'Nexa Screen Share',
              'version': appVersion,
              'deviceId': store.deviceId,
              'deviceName': store.deviceName,
              'platform': store.platform,
              'message': message,
              'contact': contact,
            }),
          )
          .timeout(const Duration(seconds: 15));
      if (res.statusCode >= 200 && res.statusCode < 300) {
        try {
          final j = jsonDecode(res.body) as Map<String, dynamic>;
          final id = '${j['id'] ?? j['reportId'] ?? ''}';
          if (id.isNotEmpty) await store.setLastReportId(id);
        } catch (_) {}
        return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
