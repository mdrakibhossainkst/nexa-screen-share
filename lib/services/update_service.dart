import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'discovery.dart' show appVersion;
import 'native_bridge.dart';
import 'store.dart';

class UpdateInfo {
  final String version;
  final String notes;
  final String downloadUrl;
  final String fileName;
  UpdateInfo(this.version, this.notes, this.downloadUrl, this.fileName);
}

/// Update system like the other Nexa software:
/// check on open, own-logo popup, in-app download with progress, then install.
/// Desktop running in background rechecks periodically.
class UpdateService extends ChangeNotifier {
  final AppStore store;
  final NativeBridge native;
  UpdateService(this.store, this.native);

  UpdateInfo? available;
  bool checking = false;
  bool downloading = false;
  double downloadProgress = 0;
  String? error;
  Timer? _periodic;

  static const _repo = 'mdrakibhossainkst/nexa-screen-share';

  void startPeriodicChecks() {
    _periodic?.cancel();
    if (store.isDesktop) {
      _periodic = Timer.periodic(
          const Duration(hours: 6), (_) => check(silent: true));
    }
  }

  int _compare(String a, String b) {
    final pa = a.replaceAll('v', '').split('.').map(int.tryParse).toList();
    final pb = b.replaceAll('v', '').split('.').map(int.tryParse).toList();
    for (var i = 0; i < 3; i++) {
      final x = i < pa.length ? (pa[i] ?? 0) : 0;
      final y = i < pb.length ? (pb[i] ?? 0) : 0;
      if (x != y) return x.compareTo(y);
    }
    return 0;
  }

  Future<UpdateInfo?> check({bool silent = false}) async {
    if (checking) return available;
    checking = true;
    error = null;
    notifyListeners();
    try {
      final res = await http
          .get(Uri.parse(
              'https://api.github.com/repos/$_repo/releases/latest'))
          .timeout(const Duration(seconds: 15));
      if (res.statusCode == 200) {
        final j = jsonDecode(res.body) as Map<String, dynamic>;
        final tag = '${j['tag_name'] ?? ''}';
        if (_compare(tag, appVersion) > 0) {
          final assets = (j['assets'] as List?) ?? [];
          Map<String, dynamic>? asset;
          for (final a in assets) {
            final name = '${(a as Map)['name']}'.toLowerCase();
            final match = store.platform == 'android'
                ? name.endsWith('.apk')
                : store.platform == 'windows'
                    ? (name.endsWith('.exe') || name.endsWith('.zip'))
                    : name.endsWith('.dmg');
            if (match) {
              asset = Map<String, dynamic>.from(a);
              break;
            }
          }
          if (asset != null) {
            available = UpdateInfo(
              tag.replaceAll('v', ''),
              '${j['body'] ?? ''}',
              '${asset['browser_download_url']}',
              '${asset['name']}',
            );
          }
        } else {
          available = null;
        }
      } else if (!silent) {
        error = 'Could not check for updates right now.';
      }
    } catch (_) {
      if (!silent) error = 'Could not check for updates right now.';
    }
    checking = false;
    notifyListeners();
    return available;
  }

  /// Download inside the app with progress, then install.
  Future<bool> downloadAndInstall() async {
    final info = available;
    if (info == null || downloading) return false;
    downloading = true;
    downloadProgress = 0;
    error = null;
    notifyListeners();
    try {
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/${info.fileName}');
      final client = http.Client();
      final req = http.Request('GET', Uri.parse(info.downloadUrl));
      final res = await client.send(req);
      final total = res.contentLength ?? 0;
      var received = 0;
      final sink = file.openWrite();
      await for (final chunk in res.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) {
          downloadProgress = received / total;
          notifyListeners();
        }
      }
      await sink.close();
      client.close();
      downloading = false;
      notifyListeners();
      if (store.platform == 'android') {
        return await native.installApk(file.path);
      } else if (store.platform == 'windows') {
        await Process.start(file.path, [],
            mode: ProcessStartMode.detached);
        return true;
      } else if (store.platform == 'macos') {
        await Process.start('open', [file.path],
            mode: ProcessStartMode.detached);
        return true;
      }
      return false;
    } catch (e) {
      downloading = false;
      error = 'Update download failed. Check your internet and try again.';
      notifyListeners();
      return false;
    }
  }

  @override
  void dispose() {
    _periodic?.cancel();
    super.dispose();
  }
}
