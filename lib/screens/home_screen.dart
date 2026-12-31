import 'dart:async';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../services/app_services.dart';
import '../services/models.dart';
import '../services/session.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'qr_scan_screen.dart';
import 'viewer_screen.dart';

class HomeScreen extends StatefulWidget {
  final AppServices services;
  const HomeScreen({super.key, required this.services});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  String _qrPayload = '';
  Timer? _qrRefresh;

  AppServices get s => widget.services;

  @override
  void initState() {
    super.initState();
    _refreshQr();
    _qrRefresh =
        Timer.periodic(const Duration(seconds: 30), (_) => _refreshQr());
    s.session.addListener(_onSession);
  }

  @override
  void dispose() {
    _qrRefresh?.cancel();
    s.session.removeListener(_onSession);
    super.dispose();
  }

  bool _viewerOpen = false;
  void _onSession() {
    if (!mounted) return;
    if (s.session.isViewing && !_viewerOpen) {
      _viewerOpen = true;
      Navigator.of(context)
          .push(MaterialPageRoute(
              builder: (_) => ViewerScreen(services: s)))
          .then((_) => _viewerOpen = false);
    }
    setState(() {});
  }

  Future<void> _refreshQr() async {
    final payload = await s.session.qrPayload();
    if (mounted) setState(() => _qrPayload = payload);
  }

  Future<void> _connect(NearbyDevice device) async {
    await s.session.connectTo(device);
  }

  Future<void> _scanQr() async {
    final result = await Navigator.of(context).push<String>(
        MaterialPageRoute(builder: (_) => const QrScanScreen()));
    if (result != null && mounted) {
      await s.session.connectByQr(result);
    }
  }

  @override
  Widget build(BuildContext context) {
    final desktop = s.store.isDesktop;
    return ListenableBuilder(
      listenable: Listenable.merge([s.discovery, s.session, s.store]),
      builder: (context, _) {
        final devices = s.discovery.devices;
        final session = s.session;
        return Scaffold(
          body: SafeArea(
            child: desktop
                ? _desktopLayout(context, devices)
                : _mobileLayout(context, devices),
          ),
          bottomNavigationBar: session.isHosting
              ? _hostingBar(context)
              : null,
        );
      },
    );
  }

  Widget _hostingBar(BuildContext context) {
    return Container(
      color: NexaColors.primary,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          const Icon(Icons.screen_share, color: Colors.white),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Sharing your screen to ${s.session.peerName ?? 'device'}',
              style: const TextStyle(
                  color: Colors.white, fontWeight: FontWeight.w700),
            ),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: NexaColors.primary,
              minimumSize: const Size(0, 40),
            ),
            onPressed: () => s.session.disconnect(),
            child: const Text('Stop'),
          ),
        ],
      ),
    );
  }

  Widget _statusBanner(BuildContext context) {
    final session = s.session;
    if (session.statusMessage == null &&
        session.state != SessionState.connecting &&
        session.state != SessionState.waitingAccept &&
        session.state != SessionState.reconnecting) {
      return const SizedBox.shrink();
    }
    final busy = session.state == SessionState.connecting ||
        session.state == SessionState.waitingAccept ||
        session.state == SessionState.reconnecting;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            if (busy)
              const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2.5))
            else
              const Icon(Icons.info_outline, color: NexaColors.primary),
            const SizedBox(width: 12),
            Expanded(child: Text(session.statusMessage ?? 'Connecting…')),
            if (busy)
              TextButton(
                  onPressed: () => s.session.disconnect(),
                  child: const Text('Cancel')),
          ],
        ),
      ),
    );
  }

  Widget _deviceTile(BuildContext context, NearbyDevice d) {
    final trusted = s.store.isTrusted(d.deviceId);
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: () => _connect(d),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: context.card2,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(platformIcon(d.platform),
                    size: 28, color: NexaColors.primary),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(d.name,
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        const GreenDot(),
                        const SizedBox(width: 6),
                        Text(
                          trusted
                              ? 'Trusted • Auto connect'
                              : '${d.platformLabel} • Tap to connect',
                          style:
                              TextStyle(color: context.muted, fontSize: 13),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right),
            ],
          ),
        ),
      ),
    );
  }

  Widget _emptyDevices(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(22),
        child: Column(
          children: [
            Icon(Icons.wifi_find, size: 40, color: context.muted),
            const SizedBox(height: 10),
            const Text('No devices found yet',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            const SizedBox(height: 6),
            Text(
              'Open Nexa Screen Share on your other device and keep both '
              'on the same Wi-Fi network. It will appear here by name.',
              textAlign: TextAlign.center,
              style: TextStyle(color: context.muted),
            ),
          ],
        ),
      ),
    );
  }

  Widget _badges(BuildContext context) {
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        InfoBadge(
            icon: Icons.diamond_outlined, label: s.store.quality.label),
        InfoBadge(
            icon: s.store.soundOn ? Icons.volume_up : Icons.volume_off,
            label: s.store.soundOn ? 'Sound on' : 'Sound off'),
      ],
    );
  }

  Widget _mobileLayout(BuildContext context, List<NearbyDevice> devices) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 24),
      children: [
        const AppHeader(),
        const SizedBox(height: 18),
        _statusBanner(context),
        if (s.session.statusMessage != null) const SizedBox(height: 14),
        SectionTitle(
            title: 'Nearby devices',
            trailing: devices.isEmpty ? null : '${devices.length} found'),
        const SizedBox(height: 12),
        if (devices.isEmpty)
          _emptyDevices(context)
        else
          ...devices.map((d) => Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _deviceTile(context, d),
              )),
        const SizedBox(height: 8),
        FilledButton.icon(
          onPressed: _scanQr,
          icon: const Icon(Icons.qr_code_scanner, size: 26),
          label: const Padding(
            padding: EdgeInsets.symmetric(vertical: 6),
            child: Text('Scan QR', style: TextStyle(fontSize: 18)),
          ),
        ),
        const SizedBox(height: 6),
        Center(
          child: Text('Scan to connect directly, no accept needed',
              style: TextStyle(color: context.muted, fontSize: 13)),
        ),
        const SizedBox(height: 16),
        Card(
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: () => _showMyQr(context),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Container(
                    width: 52,
                    height: 52,
                    decoration: BoxDecoration(
                      color: context.card2,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Icon(Icons.screen_share,
                        size: 28, color: NexaColors.primary),
                  ),
                  const SizedBox(width: 14),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Share my screen',
                            style: TextStyle(
                                fontSize: 16, fontWeight: FontWeight.w700)),
                        SizedBox(height: 3),
                        Text('Show a QR code for another device to scan'),
                      ],
                    ),
                  ),
                  const Icon(Icons.chevron_right),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 16),
        _badges(context),
      ],
    );
  }

  Widget _desktopLayout(BuildContext context, List<NearbyDevice> devices) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          width: 300,
          padding: const EdgeInsets.fromLTRB(20, 18, 16, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const AppHeader(),
              const SizedBox(height: 26),
              Text('DEVICES',
                  style: TextStyle(
                      color: context.muted,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.2)),
              const SizedBox(height: 10),
              Expanded(
                child: devices.isEmpty
                    ? Text(
                        'No devices found yet. Open the app on your phone '
                        'on the same network.',
                        style: TextStyle(color: context.muted))
                    : ListView(
                        children: devices
                            .map((d) => Padding(
                                  padding: const EdgeInsets.only(bottom: 10),
                                  child: _deviceTile(context, d),
                                ))
                            .toList(),
                      ),
              ),
              const Divider(),
              const SizedBox(height: 10),
              Text('Runs in background — quit from '
                  '${s.store.platform == 'macos' ? 'menu bar' : 'tray'}',
                  style: TextStyle(color: context.muted, fontSize: 12.5)),
            ],
          ),
        ),
        VerticalDivider(width: 1, color: context.border),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(26, 22, 26, 24),
            children: [
              const Text('Your screens',
                  style:
                      TextStyle(fontSize: 26, fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text(
                'Connect from your phone to see and control this computer, '
                'or tap a device on the left to view it here.',
                style: TextStyle(color: context.muted),
              ),
              const SizedBox(height: 18),
              _statusBanner(context),
              if (s.session.statusMessage != null) const SizedBox(height: 14),
              FutureBuilder(
                future: s.native.getDisplays(),
                builder: (context, snap) {
                  final displays = snap.data ?? [];
                  if (displays.isEmpty) return const SizedBox.shrink();
                  return Wrap(
                    spacing: 14,
                    runSpacing: 14,
                    children: displays
                        .map((d) => Container(
                              width: 300,
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: Theme.of(context).cardTheme.color,
                                borderRadius: BorderRadius.circular(18),
                                border: Border.all(color: context.border),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      const Icon(Icons.monitor,
                                          color: NexaColors.primary),
                                      const SizedBox(width: 8),
                                      Expanded(
                                          child: Text(d.name,
                                              style: const TextStyle(
                                                  fontWeight:
                                                      FontWeight.w700))),
                                      if (s.session.isHosting) ...[
                                        const GreenDot(),
                                        const SizedBox(width: 5),
                                        const Text('Live',
                                            style: TextStyle(
                                                color: NexaColors.green,
                                                fontWeight: FontWeight.w700)),
                                      ],
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  Text('${d.width} × ${d.height}'
                                      '${d.primary ? ' • Main display' : ''}',
                                      style: TextStyle(color: context.muted)),
                                ],
                              ),
                            ))
                        .toList(),
                  );
                },
              ),
              const SizedBox(height: 20),
              LayoutBuilder(
                builder: (context, constraints) {
                  final qrCard = ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 460),
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(18),
                        child: Row(
                          children: [
                            if (_qrPayload.isNotEmpty)
                              Container(
                                color: Colors.white,
                                padding: const EdgeInsets.all(8),
                                child: QrImageView(
                                    data: _qrPayload, size: 132),
                              ),
                            const SizedBox(width: 16),
                            Expanded(
                              child: Column(
                                crossAxisAlignment:
                                    CrossAxisAlignment.start,
                                children: [
                                  const Text('Scan to connect',
                                      style: TextStyle(
                                          fontSize: 17,
                                          fontWeight: FontWeight.w800)),
                                  const SizedBox(height: 6),
                                  Text(
                                    'Open Nexa Screen Share on your phone '
                                    'and scan this code. It connects directly.',
                                    style:
                                        TextStyle(color: context.muted),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                  // Narrow window: badges wrap below the QR card instead
                  // of being clipped at the right edge.
                  if (constraints.maxWidth < 780) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        qrCard,
                        const SizedBox(height: 16),
                        _badges(context),
                      ],
                    );
                  }
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      qrCard,
                      const SizedBox(width: 16),
                      Expanded(child: _badges(context)),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  void _showMyQr(BuildContext context) {
    _refreshQr();
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Share my screen'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_qrPayload.isNotEmpty)
              Container(
                color: Colors.white,
                padding: const EdgeInsets.all(10),
                child: QrImageView(data: _qrPayload, size: 220),
              ),
            const SizedBox(height: 14),
            Text(
              'Scan this with Nexa Screen Share on the other device. '
              'It connects directly. The code changes every minute.',
              textAlign: TextAlign.center,
              style: TextStyle(color: context.muted),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Close')),
        ],
      ),
    );
  }
}
