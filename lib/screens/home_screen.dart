import 'dart:async';

import 'package:flutter/services.dart';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../services/app_services.dart';
import '../services/models.dart';
import '../services/session.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'devices_screen.dart';
import 'qr_scan_screen.dart';
import 'settings_screen.dart';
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
  final ScrollController _mobileScroll = ScrollController();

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
    _mobileScroll.dispose();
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
                        Expanded(
                          child: Text(
                            trusted
                                ? 'Trusted • Auto connect'
                                : '${d.platformLabel} • Tap to connect',
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: context.muted, fontSize: 13),
                          ),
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
    // Design 2 "Dual Actions": two action tiles on top, compact
    // nearby-device list below, badges fully inside.
    return SingleChildScrollView(
      controller: _mobileScroll,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
        AppHeader(
          trailing: IconButton(
            style: IconButton.styleFrom(
              backgroundColor: Theme.of(context).cardTheme.color,
              side: BorderSide(color: context.border),
            ),
            icon: const Icon(Icons.notifications_none, size: 21),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => SettingsScreen(services: s))),
          ),
        ),
        const SizedBox(height: 18),
        _statusBanner(context),
        if (s.session.statusMessage != null) const SizedBox(height: 14),
        Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Material(
                color: NexaColors.primary,
                borderRadius: BorderRadius.circular(22),
                child: InkWell(
                  borderRadius: BorderRadius.circular(22),
                  onTap: _scanQr,
                  child: Container(
                    height: 196,
                    padding: const EdgeInsets.all(18),
                    child: const Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.qr_code_2, size: 44, color: Colors.white),
                        Spacer(),
                        Text('Scan QR',
                            style: TextStyle(
                                color: Colors.white,
                                fontSize: 19,
                                fontWeight: FontWeight.w800)),
                        SizedBox(height: 4),
                        Row(
                          children: [
                            Expanded(
                              child: Text('Connect directly',
                                  style: TextStyle(
                                      color: Colors.white70, fontSize: 13)),
                            ),
                            Icon(Icons.arrow_forward,
                                size: 18, color: Colors.white),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Card(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(22),
                  side: BorderSide(color: context.border),
                ),
                child: InkWell(
                  borderRadius: BorderRadius.circular(22),
                  onTap: () => _showMyQr(context),
                  child: Container(
                    height: 196,
                    padding: const EdgeInsets.all(18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 46,
                              height: 46,
                              decoration: BoxDecoration(
                                color: context.card2,
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: const Icon(Icons.screen_share,
                                  size: 24, color: NexaColors.primary),
                            ),
                            const Spacer(),
                            Icon(Icons.chevron_right,
                                color: context.muted),
                          ],
                        ),
                        const Spacer(),
                        const Text('Share my screen',
                            style: TextStyle(
                                fontSize: 17, fontWeight: FontWeight.w800)),
                        const SizedBox(height: 5),
                        Text(
                          'Show a QR code for another device to scan',
                          style:
                              TextStyle(color: context.muted, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 24),
        Row(
          children: [
            const Text('Nearby devices',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
            const Spacer(),
            TextButton(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => DevicesScreen(services: s))),
              child: const Text('See all'),
            ),
          ],
        ),
        const SizedBox(height: 6),
        if (devices.isEmpty)
          _emptyDevices(context)
        else
          ...devices.map((d) => Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _deviceTile(context, d),
              )),
        const SizedBox(height: 14),
        _badges(context),
        ],
      ),
    );
  }

  Widget _displayCard(BuildContext context, dynamic d, int index) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.monitor, color: NexaColors.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text('Display ${index + 1}',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                ),
                const GreenDot(),
                const SizedBox(width: 6),
                Text(d.primary ? 'Main display' : 'Extended',
                    style: TextStyle(color: context.muted, fontSize: 12.5)),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              height: 104,
              decoration: BoxDecoration(
                color: context.card2,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Stack(
                children: [
                  Positioned(
                    left: 0,
                    top: 0,
                    bottom: 0,
                    width: 120,
                    child: Container(
                      decoration: const BoxDecoration(
                        color: NexaColors.primary,
                        borderRadius: BorderRadius.only(
                          topLeft: Radius.circular(14),
                          bottomLeft: Radius.circular(14),
                        ),
                      ),
                    ),
                  ),
                  const Center(
                    child: Icon(Icons.screen_share,
                        size: 34, color: Colors.white70),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: Text('${d.width} × ${d.height}',
                      style: TextStyle(color: context.muted)),
                ),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 38)),
                  onPressed: () => ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                        content: Text(
                            'Connect from your phone to view this display.')),
                  ),
                  child: const Text('View'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _desktopLayout(BuildContext context, List<NearbyDevice> devices) {
    // Design 1: devices column, Your screens with display previews side
    // by side, badges top-right fully inside, QR card below.
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          width: 252,
          padding: const EdgeInsets.fromLTRB(20, 22, 16, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('DEVICES',
                  style: TextStyle(
                      color: context.muted,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.2)),
              const SizedBox(height: 12),
              Expanded(
                child: devices.isEmpty
                    ? Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: Theme.of(context).cardTheme.color,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: context.border),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.wifi_find,
                                size: 30, color: context.muted),
                            const SizedBox(height: 10),
                            const Text('No devices found yet',
                                style:
                                    TextStyle(fontWeight: FontWeight.w700)),
                            const SizedBox(height: 5),
                            Text(
                              'Open the app on your phone on the same '
                              'network and it will appear here by name.',
                              style: TextStyle(
                                  color: context.muted, fontSize: 13),
                            ),
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                const GreenDot(),
                                const SizedBox(width: 7),
                                Expanded(
                                  child: Text('Connected • Same network',
                                      style: TextStyle(
                                          color: context.muted,
                                          fontSize: 12.5)),
                                ),
                              ],
                            ),
                          ],
                        ),
                      )
                    : ListView(
                        children: devices
                            .map((d) => Padding(
                                  padding: const EdgeInsets.only(bottom: 10),
                                  child: _deviceTile(context, d),
                                ))
                            .toList(),
                      ),
              ),
            ],
          ),
        ),
        VerticalDivider(width: 1, color: context.border),
        Expanded(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1120),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(26, 26, 26, 28),
                children: [
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 16,
                    runSpacing: 12,
                    children: [
                      const Text('Your screens',
                          style: TextStyle(
                              fontSize: 26, fontWeight: FontWeight.w800)),
                      _badges(context),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Connect from your phone to see and control this '
                    'computer, or tap a device on the left to view it here.',
                    style: TextStyle(color: context.muted),
                  ),
                  const SizedBox(height: 20),
                  _statusBanner(context),
                  if (s.session.statusMessage != null)
                    const SizedBox(height: 14),
                  FutureBuilder(
                    future: s.native.getDisplays(),
                    builder: (context, snap) {
                      final displays = snap.data ?? [];
                      if (displays.isEmpty) {
                        return const SizedBox.shrink();
                      }
                      return LayoutBuilder(
                        builder: (context, constraints) {
                          if (constraints.maxWidth < 620 ||
                              displays.length == 1) {
                            return Column(
                              children: [
                                for (var i = 0; i < displays.length; i++)
                                  Padding(
                                    padding: EdgeInsets.only(
                                        bottom:
                                            i == displays.length - 1 ? 0 : 14),
                                    child:
                                        _displayCard(context, displays[i], i),
                                  ),
                              ],
                            );
                          }
                          return Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              for (var i = 0; i < displays.length; i++) ...[
                                if (i > 0) const SizedBox(width: 14),
                                Expanded(
                                    child: _displayCard(
                                        context, displays[i], i)),
                              ],
                            ],
                          );
                        },
                      );
                    },
                  ),
                  const SizedBox(height: 18),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final qr = Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (_qrPayload.isNotEmpty)
                                Container(
                                  color: Colors.white,
                                  padding: const EdgeInsets.all(8),
                                  child: QrImageView(
                                      data: _qrPayload, size: 124),
                                ),
                              const SizedBox(width: 18),
                              Flexible(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Text('Scan to connect',
                                        style: TextStyle(
                                            fontSize: 18,
                                            fontWeight: FontWeight.w800)),
                                    const SizedBox(height: 6),
                                    Text(
                                      'Open Nexa Screen Share on your '
                                      'phone and scan this code. '
                                      'It connects directly.',
                                      style:
                                          TextStyle(color: context.muted),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          );
                          final ready = Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const GreenDot(),
                                  const SizedBox(width: 8),
                                  const Text('Ready to connect',
                                      style: TextStyle(
                                          fontWeight: FontWeight.w700)),
                                ],
                              ),
                              const SizedBox(height: 5),
                              Text('Waiting for a phone on this network…',
                                  style: TextStyle(
                                      color: context.muted, fontSize: 13)),
                              const SizedBox(height: 14),
                              FilledButton.icon(
                                style: FilledButton.styleFrom(
                                    minimumSize: const Size(0, 46)),
                                onPressed: _qrPayload.isEmpty
                                    ? null
                                    : () async {
                                        await Clipboard.setData(
                                            ClipboardData(text: _qrPayload));
                                        if (context.mounted) {
                                          ScaffoldMessenger.of(context)
                                              .showSnackBar(const SnackBar(
                                                  content: Text(
                                                      'Connect code copied.')));
                                        }
                                      },
                                icon: const Icon(Icons.link, size: 19),
                                label: const Text('Copy link'),
                              ),
                            ],
                          );
                          if (constraints.maxWidth < 720) {
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                qr,
                                const SizedBox(height: 18),
                                ready,
                              ],
                            );
                          }
                          return Row(
                            children: [
                              Expanded(child: qr),
                              const SizedBox(width: 24),
                              ready,
                            ],
                          );
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _showMyQr(BuildContext context) async {
    await _refreshQr();
    if (!context.mounted) return;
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
              )
            else
              const SizedBox(
                width: 220,
                height: 220,
                child: Center(child: CircularProgressIndicator()),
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
