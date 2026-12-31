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

  /// Expected size in bytes when the source reports it (0 = unknown).
  final int sizeBytes;
  UpdateInfo(
    this.version,
    this.notes,
    this.downloadUrl,
    this.fileName, {
    this.sizeBytes = 0,
  });
}

/// Compares two dotted versions ("v0.1.1", "0.1.1+2", "0.2").
/// Returns > 0 when [a] is newer than [b], < 0 when older, 0 when equal.
int compareVersions(String a, String b) {
  List<int> parts(String v) => v
      .trim()
      .replaceFirst(RegExp(r'^[vV]'), '')
      .split('+')
      .first
      .split('-')
      .first
      .split('.')
      .map((p) => int.tryParse(p) ?? 0)
      .toList();
  final pa = parts(a);
  final pb = parts(b);
  final len = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < len; i++) {
    final x = i < pa.length ? pa[i] : 0;
    final y = i < pb.length ? pb[i] : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}

/// Picks the installable asset for [platform] from a release asset list.
/// Windows always gets the Setup .exe, never the portable .zip.
Map<String, dynamic>? assetForPlatform(List<dynamic> assets, String platform) {
  Map<String, dynamic>? fallback;
  for (final a in assets) {
    if (a is! Map) continue;
    final m = Map<String, dynamic>.from(a);
    final name = '${m['name'] ?? ''}'.toLowerCase();
    final isPrimary = switch (platform) {
      'android' => name.endsWith('.apk'),
      'windows' => name.endsWith('.exe'),
      'macos' => name.endsWith('.dmg'),
      _ => false,
    };
    if (isPrimary) return m;
    if (platform == 'windows' && name.endsWith('.zip')) fallback ??= m;
  }
  // A zip cannot be run as an installer, so it is never an update file.
  return platform == 'windows' ? null : fallback;
}

/// Parses the website /api/latest answer:
/// {"version":"0.1.1","date":"2026-12-31","released":true,
///  "assets":[{"name":"...apk","size":123}, ...]}
/// Returns the update when it is newer than [currentVersion], else null.
/// Throws [FormatException] when the answer is not usable, so the caller
/// can fall back to GitHub instead of silently reporting "no update".
UpdateInfo? parseWebsiteLatest(
  Map<String, dynamic> j,
  String platform,
  String currentVersion,
) {
  final version = '${j['version'] ?? ''}'.trim();
  if (version.isEmpty) throw const FormatException('no version');
  if (j['released'] == false) return null;
  if (compareVersions(version, currentVersion) <= 0) return null;
  final assets = j['assets'];
  if (assets is! List) throw const FormatException('no assets');
  final asset = assetForPlatform(assets, platform);
  if (asset == null) throw const FormatException('no asset for platform');
  final route = switch (platform) {
    'android' => 'android',
    'windows' => 'windows',
    'macos' => 'mac',
    _ => platform,
  };
  return UpdateInfo(
    version.replaceFirst(RegExp(r'^[vV]'), ''),
    '${j['notes'] ?? j['body'] ?? ''}',
    // The website route redirects to the exact release file; it has no
    // GitHub-API rate limit, unlike api.github.com (60/hour/IP).
    'https://nexascreenshare.pages.dev/download/$route',
    '${asset['name']}',
    sizeBytes: (asset['size'] as num?)?.toInt() ?? 0,
  );
}

/// Parses a GitHub releases/latest answer (fallback source only).
UpdateInfo? parseGitHubLatest(
  Map<String, dynamic> j,
  String platform,
  String currentVersion,
) {
  final tag = '${j['tag_name'] ?? ''}'.trim();
  if (tag.isEmpty) throw const FormatException('no tag');
  if (j['draft'] == true) return null;
  if (compareVersions(tag, currentVersion) <= 0) return null;
  final assets = j['assets'];
  if (assets is! List) throw const FormatException('no assets');
  final asset = assetForPlatform(assets, platform);
  if (asset == null) throw const FormatException('no asset for platform');
  final url = '${asset['browser_download_url'] ?? ''}';
  if (url.isEmpty) throw const FormatException('no download url');
  return UpdateInfo(
    tag.replaceFirst(RegExp(r'^[vV]'), ''),
    '${j['body'] ?? ''}',
    url,
    '${asset['name']}',
    sizeBytes: (asset['size'] as num?)?.toInt() ?? 0,
  );
}

/// Update system like the other Nexa software:
/// check on open, own-logo popup + notification, in-app download with
/// progress, then install. The website /api/latest is the primary source
/// (no rate limit); GitHub is only a fallback. A failed check retries
/// with backoff while the app runs, and a running app rechecks every
/// 6 hours on mobile and desktop alike. Nothing runs in the background
/// after the app is closed, so there is no extra battery drain.
class UpdateService extends ChangeNotifier {
  final AppStore store;
  final NativeBridge native;
  UpdateService(this.store, this.native);

  UpdateInfo? available;
  bool checking = false;
  bool downloading = false;
  double downloadProgress = 0;
  String? error;
  DateTime? lastCheckedAt;

  /// Called once per newly found version (popup + notification in the UI).
  void Function(UpdateInfo info)? onUpdateFound;

  Timer? _periodic;
  Timer? _retry;
  int _failures = 0;
  String _announcedVersion = '';

  static const _websiteLatest = 'https://nexascreenshare.pages.dev/api/latest';
  static const _repo = 'mdrakibhossainkst/nexa-screen-share';

  void startPeriodicChecks() {
    _periodic?.cancel();
    _periodic = Timer.periodic(
      const Duration(hours: 6),
      (_) => check(silent: true),
    );
  }

  /// Recheck when the app comes back to the front, at most every 30 min.
  Future<void> checkOnResume() async {
    final last = lastCheckedAt;
    if (last != null &&
        DateTime.now().difference(last) < const Duration(minutes: 30)) {
      return;
    }
    await check(silent: true);
  }

  void _scheduleRetry() {
    _retry?.cancel();
    // 1, 2, 4, 8, 15, 15... minutes while the app stays open.
    final shift = _failures - 1 > 4 ? 4 : _failures - 1;
    final minutes = shift < 4 ? (1 << shift) : 15;
    _retry = Timer(Duration(minutes: minutes), () => check(silent: true));
  }

  Future<UpdateInfo?> _fromWebsite() async {
    final res = await http
        .get(Uri.parse(_websiteLatest), headers: {'Accept': 'application/json'})
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      throw HttpException('website ${res.statusCode}');
    }
    final j = jsonDecode(res.body);
    if (j is! Map) throw const FormatException('not a map');
    return parseWebsiteLatest(
      Map<String, dynamic>.from(j),
      store.platform,
      appVersion,
    );
  }

  Future<UpdateInfo?> _fromGitHub() async {
    final res = await http
        .get(
          Uri.parse('https://api.github.com/repos/$_repo/releases/latest'),
          headers: {'Accept': 'application/vnd.github+json'},
        )
        .timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) {
      // 403/429 here is usually the unauthenticated 60/hour/IP limit.
      throw HttpException('github ${res.statusCode}');
    }
    final j = jsonDecode(res.body);
    if (j is! Map) throw const FormatException('not a map');
    return parseGitHubLatest(
      Map<String, dynamic>.from(j),
      store.platform,
      appVersion,
    );
  }

  Future<UpdateInfo?> check({bool silent = false}) async {
    if (checking) return available;
    checking = true;
    error = null;
    notifyListeners();
    var succeeded = false;
    try {
      try {
        available = await _fromWebsite();
        succeeded = true;
      } catch (_) {
        available = await _fromGitHub();
        succeeded = true;
      }
    } catch (_) {
      succeeded = false;
    }
    checking = false;
    if (succeeded) {
      _failures = 0;
      _retry?.cancel();
      lastCheckedAt = DateTime.now();
      final info = available;
      if (info != null && info.version != _announcedVersion) {
        _announcedVersion = info.version;
        onUpdateFound?.call(info);
      }
    } else {
      _failures++;
      _scheduleRetry();
      if (!silent) error = 'Could not check for updates right now.';
    }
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
    final client = http.Client();
    File? file;
    try {
      final dir = await getTemporaryDirectory();
      file = File('${dir.path}/${info.fileName}');
      final req = http.Request('GET', Uri.parse(info.downloadUrl));
      final res = await client.send(req).timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) {
        throw HttpException('download ${res.statusCode}');
      }
      final total = res.contentLength ?? info.sizeBytes;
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
      if (info.sizeBytes > 0 && received != info.sizeBytes) {
        throw const HttpException('incomplete download');
      }
      downloadProgress = 1;
      downloading = false;
      notifyListeners();
      if (store.platform == 'android') {
        return await native.installApk(file.path);
      } else if (store.platform == 'windows') {
        await Process.start(file.path, [], mode: ProcessStartMode.detached);
        return true;
      } else if (store.platform == 'macos') {
        await Process.start('open', [
          file.path,
        ], mode: ProcessStartMode.detached);
        return true;
      }
      return false;
    } catch (e) {
      downloading = false;
      error = 'Update download failed. Check your internet and try again.';
      try {
        if (file != null && await file.exists()) await file.delete();
      } catch (_) {}
      notifyListeners();
      return false;
    } finally {
      client.close();
    }
  }

  @override
  void dispose() {
    _periodic?.cancel();
    _retry?.cancel();
    super.dispose();
  }
}
