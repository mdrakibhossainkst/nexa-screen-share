import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:launch_at_startup/launch_at_startup.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:video_player/video_player.dart';
import 'package:window_manager/window_manager.dart';

import 'screens/about_screen.dart';
import 'screens/devices_screen.dart';
import 'screens/home_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/update_dialog.dart';
import 'services/app_services.dart';
import 'theme.dart';
import 'widgets/common.dart';

late final AppServices services;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  services = AppServices.create();
  final fallbackName = await services.native.deviceName();
  await services.store.load(fallbackName);

  if (services.store.isDesktop) {
    await windowManager.ensureInitialized();
    // Fit the window inside the actual screen so nothing (including the
    // left navigation) is ever clipped on smaller displays.
    final view = WidgetsBinding.instance.platformDispatcher.views.first;
    final screen = view.physicalSize / view.devicePixelRatio;
    final fitWidth = screen.width - 40 < 1180 ? screen.width - 40 : 1180.0;
    final fitHeight = screen.height - 60 < 760 ? screen.height - 60 : 760.0;
    final options = WindowOptions(
      size: Size(fitWidth, fitHeight),
      minimumSize: const Size(880, 560),
      center: true,
      title: 'Nexa Screen Share',
    );
    await windowManager.waitUntilReadyToShow(options, () async {
      await windowManager.show();
      await windowManager.focus();
    });
    // Closing the window keeps it running in the background;
    // quit only from the tray / menu bar icon.
    await windowManager.setPreventClose(true);
    final packageInfo = await PackageInfo.fromPlatform();
    launchAtStartup.setup(
      appName: 'Nexa Screen Share',
      appPath: Platform.resolvedExecutable,
      packageName: packageInfo.packageName,
    );
    if (services.store.autoStart) {
      try {
        await launchAtStartup.enable();
      } catch (_) {}
    }
  }

  await services.session.startServer();
  await services.discovery.start();
  runApp(const NexaScreenShareApp());
}

class NexaScreenShareApp extends StatelessWidget {
  const NexaScreenShareApp({super.key});
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: services.store,
      builder: (context, _) => MaterialApp(
        title: 'Nexa Screen Share',
        debugShowCheckedModeBanner: false,
        theme: nexaTheme(Brightness.light),
        darkTheme: nexaTheme(Brightness.dark),
        themeMode: services.store.themeMode,
        home: const SplashGate(),
      ),
    );
  }
}

/// Logo splash with Nexa Software Hub branding at the very bottom,
/// present from the first frame. The owner's own splash video will
/// replace this after he approves the branded version.
class SplashGate extends StatefulWidget {
  const SplashGate({super.key});
  @override
  State<SplashGate> createState() => _SplashGateState();
}

class _SplashGateState extends State<SplashGate> {
  bool _done = false;
  bool _blocked = false;
  VideoPlayerController? _video;

  @override
  void dispose() {
    _video?.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _boot();
  }

  Future<void> _boot() async {
    final integrity = await services.native.checkIntegrity();
    if (!integrity.ok) {
      if (mounted) setState(() => _blocked = true);
      return;
    }
    // Owner-approved splash video (no sound): Hub logo + name + slogan
    // are already in the video at the very bottom from the first frame.
    try {
      final asset = services.store.isDesktop
          ? 'assets/splash-desktop.mp4'
          : 'assets/splash-mobile.mp4';
      _video = VideoPlayerController.asset(asset);
      await _video!.initialize();
      await _video!.setVolume(0);
      await _video!.play();
      if (mounted) setState(() {});
      await Future.delayed(const Duration(milliseconds: 3200));
    } catch (_) {
      await Future.delayed(const Duration(milliseconds: 1900));
    }
    if (mounted) setState(() => _done = true);
  }

  @override
  Widget build(BuildContext context) {
    if (_blocked) {
      return const Scaffold(
        body: Center(
          child: Padding(
            padding: EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppLogo(size: 84),
                SizedBox(height: 20),
                Text('This copy was modified',
                    style:
                        TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
                    textAlign: TextAlign.center),
                SizedBox(height: 10),
                Text(
                  'Nexa Screen Share cannot run when its package or files '
                  'are changed. Please install the original version from '
                  'Nexa Software Hub.',
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ),
      );
    }
    if (_done) return const AppShell();
    if (_video != null && _video!.value.isInitialized) {
      return Scaffold(
        backgroundColor: const Color(0xFF2F6BFF),
        body: SizedBox.expand(
          child: FittedBox(
            fit: BoxFit.cover,
            child: SizedBox(
              width: _video!.value.size.width,
              height: _video!.value.size.height,
              child: VideoPlayer(_video!),
            ),
          ),
        ),
      );
    }
    final dark = context.isDark;
    return Scaffold(
      backgroundColor: dark ? NexaColors.darkBg : NexaColors.lightBg,
      body: Stack(
        children: [
          const Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppLogo(size: 128),
                SizedBox(height: 22),
                Text('Nexa Screen Share',
                    style:
                        TextStyle(fontSize: 27, fontWeight: FontWeight.w800)),
              ],
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 26,
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Image.asset('assets/hub-logo.png', height: 30),
                    const SizedBox(width: 9),
                    const Text('Nexa Software Hub',
                        style: TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w800)),
                  ],
                ),
                const SizedBox(height: 4),
                Text('Making everyday work easier.',
                    style: TextStyle(color: context.muted, fontSize: 13)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class AppShell extends StatefulWidget {
  const AppShell({super.key});
  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell>
    with WindowListener, TrayListener {
  int _index = 0;
  bool _acceptDialogOpen = false;

  @override
  void initState() {
    super.initState();
    if (services.store.isDesktop) {
      const labels = ['Home', 'Devices', 'Settings'];
      const icons = [Icons.home_outlined, Icons.devices_outlined, Icons.settings_outlined];
      const selectedIcons = [Icons.home, Icons.devices, Icons.settings];
      return Scaffold(
        body: Row(
          children: [
            Container(
              width: 232,
              padding: const EdgeInsets.fromLTRB(18, 20, 18, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const AppHeader(),
                  const SizedBox(height: 26),
                  for (var i = 0; i < labels.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Material(
                        color: _index == i
                            ? NexaColors.primary
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(12),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => setState(() => _index = i),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 11),
                            child: Row(
                              children: [
                                Icon(
                                  _index == i ? selectedIcons[i] : icons[i],
                                  size: 20,
                                  color: _index == i
                                      ? Colors.white
                                      : context.muted,
                                ),
                                const SizedBox(width: 12),
                                Text(
                                  labels[i],
                                  style: TextStyle(
                                    fontSize: 14.5,
                                    fontWeight: _index == i
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    color: _index == i
                                        ? Colors.white
                                        : context.muted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  const Spacer(),
                  const Divider(),
                  const SizedBox(height: 10),
                  Text(
                    'Runs in background — quit from '
                    '${services.store.platform == 'macos' ? 'menu bar' : 'tray'}',
                    style: TextStyle(color: context.muted, fontSize: 12.5),
                  ),
                ],
              ),
            ),
            VerticalDivider(width: 1, color: context.border),
            Expanded(child: IndexedStack(index: _index, children: pages)),
          ],
        ),
      );
    }
    return Scaffold(
      body: IndexedStack(index: _index, children: pages),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: const [
          NavigationDestination(
              icon: Icon(Icons.home_outlined),
              selectedIcon: Icon(Icons.home),
              label: 'Home'),
          NavigationDestination(
              icon: Icon(Icons.devices_outlined),
              selectedIcon: Icon(Icons.devices),
              label: 'Devices'),
          NavigationDestination(
              icon: Icon(Icons.settings_outlined),
              selectedIcon: Icon(Icons.settings),
              label: 'Settings'),
        ],
      ),
    );
  }
}

// Referenced so About stays reachable from the shell import graph.
typedef AboutPage = AboutScreen;
