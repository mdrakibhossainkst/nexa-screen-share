import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

const _latestUrl = 'https://nexascreenshare.pages.dev/api/latest';
const _channel = MethodChannel('mChannel');
bool _started = false;
String _notifiedVersion = '';
bool _dialogOpen = false;

void startNexaUpdateCheck() {
  if (_started) return;
  _started = true;
  Timer(const Duration(seconds: 3), _check);
  // A few rechecks per day while the app stays open.
  Timer.periodic(const Duration(hours: 6), (_) => _check());
}

List<int> _parse(String v) =>
    v.split('.').map((e) => int.tryParse(e.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0).toList();

bool _isNewer(String latest, String current) {
  final a = _parse(latest), b = _parse(current);
  for (var i = 0; i < 3; i++) {
    final x = i < a.length ? a[i] : 0;
    final y = i < b.length ? b[i] : 0;
    if (x != y) return x > y;
  }
  return false;
}

/// Pick the release asset for this platform. On Windows the MSI must
/// match the running architecture (x86_64 vs aarch64/arm64): picking
/// the last .msi in the list could hand an ARM64 machine the x64
/// installer or the other way round.
Map<String, dynamic>? _pickAsset(List<Map<String, dynamic>> assets) {
  String nameOf(Map<String, dynamic> a) =>
      (a['name'] ?? '').toString().toLowerCase();
  if (Platform.isAndroid) {
    for (final a in assets) {
      if (nameOf(a).endsWith('.apk')) return a;
    }
    return null;
  }
  if (Platform.isMacOS) {
    for (final a in assets) {
      if (nameOf(a).endsWith('.dmg')) return a;
    }
    return null;
  }
  if (!Platform.isWindows) return null;
  final msis = assets.where((a) => nameOf(a).endsWith('.msi')).toList();
  if (msis.isEmpty) return null;
  final isArm = Abi.current() == Abi.windowsArm64;
  bool isArmAsset(String n) => n.contains('aarch64') || n.contains('arm64');
  bool isX64Asset(String n) =>
      n.contains('x86_64') || n.contains('x64') || n.contains('amd64');
  for (final a in msis) {
    final n = nameOf(a);
    if (isArm ? isArmAsset(n) : isX64Asset(n)) return a;
  }
  // No architecture-tagged asset for this machine: only fall back to a
  // single untagged MSI, never to the other architecture's installer.
  final untagged =
      msis.where((a) => !isArmAsset(nameOf(a)) && !isX64Asset(nameOf(a)));
  return untagged.length == 1 ? untagged.first : null;
}

Future<void> _check() async {
  try {
    final resp = await http
        .get(Uri.parse(_latestUrl))
        .timeout(const Duration(seconds: 20));
    if (resp.statusCode != 200) return;
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    if (data['released'] != true) return;
    final latest = (data['version'] ?? '').toString();
    if (latest.isEmpty) return;
    final info = await PackageInfo.fromPlatform();
    if (!_isNewer(latest, info.version)) return;
    final assets = (data['assets'] as List? ?? [])
        .whereType<Map<String, dynamic>>()
        .toList();
    final asset = _pickAsset(assets);
    if (asset == null) return;
    final name = asset['name'].toString();
    final size = (asset['size'] as num?)?.toInt() ?? 0;
    final url =
        'https://github.com/mdrakibhossainkst/nexa-screen-share/releases/download/v$latest/$name';
    if (_notifiedVersion != latest) {
      _notifiedVersion = latest;
      _notify(latest);
    }
    _showPopup(latest, name, size, url);
  } catch (_) {
    // Offline or server error: stay silent, next check will retry.
  }
}

Future<void> _notify(String version) async {
  final title = 'Nexa Screen Share $version';
  const body = 'A new version is available. Tap to update.';
  try {
    if (Platform.isAndroid) {
      await _channel.invokeMethod('nexa_notify_update', {
        'title': title,
        'body': body,
      });
    } else if (Platform.isMacOS) {
      await Process.run('osascript', [
        '-e',
        'display notification "$body" with title "$title"'
      ]);
    } else if (Platform.isWindows) {
      final script = '''
[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
\$xml = [Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent([Windows.UI.Notifications.ToastTemplateType]::ToastText02)
\$texts = \$xml.GetElementsByTagName('text')
\$texts.Item(0).AppendChild(\$xml.CreateTextNode('$title')) | Out-Null
\$texts.Item(1).AppendChild(\$xml.CreateTextNode('$body')) | Out-Null
\$toast = [Windows.UI.Notifications.ToastNotification]::new(\$xml)
[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('Nexa Screen Share').Show(\$toast)
''';
      await Process.run('powershell', ['-NoProfile', '-Command', script]);
    }
  } catch (_) {}
}

void _showPopup(String version, String name, int size, String url) {
  if (_dialogOpen) return;
  final context = globalKey.currentContext;
  if (context == null) {
    Timer(const Duration(seconds: 5),
        () => _showPopup(version, name, size, url));
    return;
  }
  _dialogOpen = true;
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      title: Row(children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Image.asset('assets/icon.png', width: 44, height: 44),
        ),
        const SizedBox(width: 12),
        const Expanded(child: Text('Update available')),
      ]),
      content: Text(
          'Nexa Screen Share $version is available.\nUpdate now to get the latest version.'),
      actions: [
        TextButton(
          onPressed: () {
            _dialogOpen = false;
            Navigator.of(ctx).pop();
          },
          child: const Text('Later'),
        ),
        FilledButton(
          onPressed: () {
            Navigator.of(ctx).pop();
            _downloadAndInstall(ctx, version, name, size, url);
          },
          child: const Text('Update'),
        ),
      ],
    ),
  ).whenComplete(() => _dialogOpen = false);
}

Future<void> _downloadAndInstall(BuildContext context, String version,
    String name, int size, String url) async {
  final progress = ValueNotifier<double?>(null);
  var cancelled = false;
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      title: Row(children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Image.asset('assets/icon.png', width: 44, height: 44),
        ),
        const SizedBox(width: 12),
        Expanded(child: Text('Downloading $version')),
      ]),
      content: ValueListenableBuilder<double?>(
        valueListenable: progress,
        builder: (_, value, __) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            LinearProgressIndicator(value: value),
            const SizedBox(height: 12),
            Text(value == null
                ? 'Starting…'
                : '${(value * 100).toStringAsFixed(0)}%'),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            cancelled = true;
            Navigator.of(ctx).pop();
          },
          child: const Text('Cancel'),
        ),
      ],
    ),
  );
  try {
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/$name');
    final client = http.Client();
    final request = http.Request('GET', Uri.parse(url));
    final response = await client.send(request);
    if (response.statusCode != 200) {
      throw Exception('Download failed (${response.statusCode})');
    }
    final total = response.contentLength ?? size;
    var received = 0;
    final sink = file.openWrite();
    await for (final chunk in response.stream) {
      if (cancelled) {
        await sink.close();
        client.close();
        return;
      }
      received += chunk.length;
      sink.add(chunk);
      if (total > 0) progress.value = received / total;
    }
    await sink.close();
    client.close();
    if (size > 0 && await file.length() != size) {
      throw Exception('Downloaded file size does not match.');
    }
    if (context.mounted) Navigator.of(context).pop();
    await _install(file.path);
  } catch (e) {
    if (context.mounted) {
      Navigator.of(context).pop();
      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Update failed'),
          content: Text('$e\nPlease try again later.'),
          actions: [
            FilledButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('OK')),
          ],
        ),
      );
    }
  } finally {
    _dialogOpen = false;
  }
}

Future<void> _install(String path) async {
  if (Platform.isAndroid) {
    await _channel.invokeMethod('nexa_install_apk', {'path': path});
  } else if (Platform.isWindows) {
    await Process.start('msiexec', ['/i', path],
        mode: ProcessStartMode.detached);
  } else if (Platform.isMacOS) {
    await Process.start('open', [path], mode: ProcessStartMode.detached);
  }
}
