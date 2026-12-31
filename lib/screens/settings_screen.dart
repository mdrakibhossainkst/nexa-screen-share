import 'package:flutter/material.dart';
import 'package:launch_at_startup/launch_at_startup.dart';

import '../services/app_services.dart';
import '../services/models.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'about_screen.dart';
import 'report_dialog.dart';
import 'update_dialog.dart';

class SettingsScreen extends StatelessWidget {
  final AppServices services;
  const SettingsScreen({super.key, required this.services});

  @override
  Widget build(BuildContext context) {
    final s = services;
    return ListenableBuilder(
      listenable: Listenable.merge([s.store, s.update]),
      builder: (context, _) {
        return Scaffold(
          appBar: AppBar(title: const Text('Settings')),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(18, 8, 18, 28),
            children: [
              _section(context, 'Appearance'),
              Card(
                child: Column(
                  children: [
                    _themeTile(context, ThemeMode.system, 'Auto (device)',
                        Icons.brightness_auto),
                    const Divider(indent: 16, endIndent: 16),
                    _themeTile(
                        context, ThemeMode.dark, 'Dark', Icons.dark_mode),
                    const Divider(indent: 16, endIndent: 16),
                    _themeTile(
                        context, ThemeMode.light, 'Light', Icons.light_mode),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              _section(context, 'Sharing'),
              Card(
                child: Column(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.high_quality,
                          color: NexaColors.primary),
                      title: const Text('Quality'),
                      subtitle: Text(s.store.quality.label),
                      trailing: PopupMenuButton<QualityMode>(
                        initialValue: s.store.quality,
                        onSelected: (q) => s.session.setQuality(q),
                        itemBuilder: (_) => QualityMode.values
                            .map((q) =>
                                PopupMenuItem(value: q, child: Text(q.label)))
                            .toList(),
                      ),
                    ),
                    const Divider(indent: 16, endIndent: 16),
                    SwitchListTile(
                      secondary: const Icon(Icons.volume_up,
                          color: NexaColors.primary),
                      title: const Text('Sound'),
                      subtitle: const Text('Send and play sound'),
                      value: s.store.soundOn,
                      onChanged: (v) => s.store.setSoundOn(v),
                    ),
                    const Divider(indent: 16, endIndent: 16),
                    SwitchListTile(
                      secondary: const Icon(Icons.content_paste,
                          color: NexaColors.primary),
                      title: const Text('Clipboard sync'),
                      subtitle:
                          const Text('Copied text goes to both devices'),
                      value: s.store.clipboardSync,
                      onChanged: (v) => s.store.setClipboardSync(v),
                    ),
                    if (s.store.isDesktop) ...[
                      const Divider(indent: 16, endIndent: 16),
                      SwitchListTile(
                        secondary: const Icon(Icons.power_settings_new,
                            color: NexaColors.primary),
                        title: const Text('Start with computer'),
                        subtitle: const Text(
                            'Runs in background when the computer turns on'),
                        value: s.store.autoStart,
                        onChanged: (v) async {
                          await s.store.setAutoStart(v);
                          try {
                            if (v) {
                              await launchAtStartup.enable();
                            } else {
                              await launchAtStartup.disable();
                            }
                          } catch (_) {}
                        },
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 20),
              _section(context, 'This device'),
              Card(
                child: ListTile(
                  leading:
                      const Icon(Icons.devices, color: NexaColors.primary),
                  title: Text(s.store.deviceName),
                  subtitle: const Text('Name shown to other devices'),
                  trailing: const Icon(Icons.edit),
                  onTap: () => _renameDevice(context),
                ),
              ),
              const SizedBox(height: 20),
              _section(context, 'Trusted devices'),
              if (s.store.trusted.isEmpty)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(18),
                    child: Text(
                      'No trusted devices yet. The first connection asks '
                      'for accept; after that the device connects directly.',
                      style: TextStyle(color: context.muted),
                    ),
                  ),
                )
              else
                Card(
                  child: Column(
                    children: [
                      for (var i = 0; i < s.store.trusted.length; i++) ...[
                        if (i > 0) const Divider(indent: 16, endIndent: 16),
                        ListTile(
                          leading: Icon(
                              platformIcon(s.store.trusted[i].platform),
                              color: NexaColors.primary),
                          title: Text(s.store.trusted[i].name),
                          subtitle: const Text('Connects without accept'),
                          trailing: IconButton(
                            icon: const Icon(Icons.delete_outline,
                                color: NexaColors.red),
                            tooltip: 'Remove',
                            onPressed: () async {
                              await s.store
                                  .removeTrusted(s.store.trusted[i].deviceId);
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                      content: Text(
                                          'Removed. Next time it will ask '
                                          'for accept again.')),
                                );
                              }
                            },
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              const SizedBox(height: 20),
              _section(context, 'App'),
              Card(
                child: Column(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.system_update,
                          color: NexaColors.primary),
                      title: const Text('Check for update'),
                      subtitle: Text(s.update.available != null
                          ? 'Version ${s.update.available!.version} is available'
                          : 'You are on the latest version'),
                      trailing: s.update.checking
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.chevron_right),
                      onTap: () async {
                        final info = await s.update.check();
                        if (!context.mounted) return;
                        if (info != null) {
                          showUpdateDialog(context, s);
                        } else {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                                content: Text(s.update.error ??
                                    'You are on the latest version.')),
                          );
                        }
                      },
                    ),
                    const Divider(indent: 16, endIndent: 16),
                    ListTile(
                      leading: const Icon(Icons.bug_report,
                          color: NexaColors.primary),
                      title: const Text('Report a problem'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => showReportDialog(context, s),
                    ),
                    const Divider(indent: 16, endIndent: 16),
                    ListTile(
                      leading: const Icon(Icons.info_outline,
                          color: NexaColors.primary),
                      title: const Text('About'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(
                            builder: (_) => AboutScreen(services: s)),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _section(BuildContext context, String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10, left: 2),
      child: Text(title,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
    );
  }

  Widget _themeTile(
      BuildContext context, ThemeMode mode, String label, IconData icon) {
    final selected = services.store.themeMode == mode;
    return ListTile(
      leading: Icon(icon, color: NexaColors.primary),
      title: Text(label),
      trailing: selected
          ? const Icon(Icons.check_circle, color: NexaColors.primary)
          : null,
      onTap: () => services.store.setThemeMode(mode),
    );
  }

  Future<void> _renameDevice(BuildContext context) async {
    final controller =
        TextEditingController(text: services.store.deviceName);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Device name'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Device name'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (name != null && name.isNotEmpty) {
      await services.store.setDeviceName(name);
    }
  }
}
