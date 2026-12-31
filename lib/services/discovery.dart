import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'models.dart';
import 'store.dart';

const discoveryPort = 47821;
const sessionPort = 47822;
const appVersion = '0.1.2';

/// Same-network discovery over UDP broadcast.
/// Devices with the app open announce themselves every 2 seconds.
class DiscoveryService extends ChangeNotifier {
  final AppStore store;
  RawDatagramSocket? _socket;
  Timer? _announceTimer;
  Timer? _pruneTimer;
  final Map<String, NearbyDevice> _devices = {};

  DiscoveryService(this.store);

  List<NearbyDevice> get devices {
    final list = _devices.values.toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    return list;
  }

  Future<void> start() async {
    try {
      _socket = await RawDatagramSocket.bind(
          InternetAddress.anyIPv4, discoveryPort,
          reuseAddress: true, reusePort: true);
      _socket!.broadcastEnabled = true;
      // Socket errors (e.g. no route to host for broadcast on some
      // networks) arrive asynchronously; without onError they become
      // unhandled exceptions that can kill startup.
      _socket!.listen(_onEvent, onError: (_) {});
    } catch (e) {
      debugPrint('discovery bind failed: $e');
    }
    _announce();
    _announceTimer =
        Timer.periodic(const Duration(seconds: 2), (_) => _announce());
    _pruneTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      final cutoff = DateTime.now().subtract(const Duration(seconds: 7));
      final before = _devices.length;
      _devices.removeWhere((_, d) => d.lastSeen.isBefore(cutoff));
      if (_devices.length != before) notifyListeners();
    });
  }

  void _announce() {
    final payload = utf8.encode(jsonEncode({
      'app': 'nexa-screen-share',
      'deviceId': store.deviceId,
      'name': store.deviceName,
      'platform': store.platform,
      'port': sessionPort,
      'version': appVersion,
    }));
    try {
      _socket?.send(payload, InternetAddress('255.255.255.255'), discoveryPort);
    } catch (_) {}
  }

  void _onEvent(RawSocketEvent event) {
    if (event != RawSocketEvent.read) return;
    final dg = _socket?.receive();
    if (dg == null) return;
    try {
      final j = jsonDecode(utf8.decode(dg.data)) as Map<String, dynamic>;
      if (j['app'] != 'nexa-screen-share') return;
      final id = '${j['deviceId']}';
      if (id == store.deviceId) return;
      final isNew = !_devices.containsKey(id);
      _devices[id] = NearbyDevice(
        deviceId: id,
        name: '${j['name']}',
        platform: '${j['platform']}',
        ip: dg.address.address,
        port: (j['port'] as num?)?.toInt() ?? sessionPort,
        version: '${j['version']}',
        lastSeen: DateTime.now(),
      );
      if (isNew) notifyListeners();
    } catch (_) {}
  }

  /// Best local IPv4 for QR code (first non-loopback private address).
  Future<String?> localIp() async {
    try {
      final interfaces = await NetworkInterface.list(
          type: InternetAddressType.IPv4, includeLoopback: false);
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (addr.address.startsWith('192.168.') ||
              addr.address.startsWith('10.') ||
              addr.address.startsWith('172.')) {
            return addr.address;
          }
        }
      }
      if (interfaces.isNotEmpty && interfaces.first.addresses.isNotEmpty) {
        return interfaces.first.addresses.first.address;
      }
    } catch (_) {}
    return null;
  }

  @override
  void dispose() {
    _announceTimer?.cancel();
    _pruneTimer?.cancel();
    _socket?.close();
    super.dispose();
  }
}
