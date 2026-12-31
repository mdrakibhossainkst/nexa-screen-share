import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/app_services.dart';
import '../services/discovery.dart' show appVersion;
import '../theme.dart';
import '../widgets/common.dart';
import 'report_dialog.dart';
import 'update_dialog.dart';

/// About Info, same style as the other Nexa software.
class AboutScreen extends StatelessWidget {
  final AppServices services;
  const AboutScreen({super.key, required this.services});

  @override
  Widget build(BuildContext context) {
    final s = services;
    return Scaffold(
      appBar: AppBar(title: const Text('About')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(22, 18, 22, 32),
        children: [
          Center(
            child: Column(
              children: [
                const AppLogo(size: 96),
                const SizedBox(height: 16),
                const Text('Nexa Screen Share',
                    style:
                        TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text('Version $appVersion',
                    style: TextStyle(color: context.muted)),
                const SizedBox(height: 10),
                Text(
                  'Share and control screens with sound between mobile, '
                  'Windows and Mac on the same network.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: context.muted, height: 1.45),
                ),
              ],
            ),
          ),
          const SizedBox(height: 28),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                children: [
                  ClipOval(
                    child: Image.asset('assets/developer.png',
                        width: 92, height: 92, fit: BoxFit.cover),
                  ),
                  const SizedBox(height: 14),
                  const Text('Developed by Md. Rakib Hossain',
                      style: TextStyle(
                          fontSize: 17, fontWeight: FontWeight.w800),
                      textAlign: TextAlign.center),
                  const SizedBox(height: 4),
                  Text('Founder & CEO, Nexa Software Hub',
                      style: TextStyle(color: context.muted),
                      textAlign: TextAlign.center),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Card(
            child: InkWell(
              borderRadius: BorderRadius.circular(18),
              onTap: () => launchUrl(
                  Uri.parse('https://nexasoftwarehub.pages.dev/'),
                  mode: LaunchMode.externalApplication),
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  children: [
                    Image.asset('assets/hub-logo.png', height: 54),
                    const SizedBox(height: 12),
                    const Text('Nexa Software Hub',
                        style: TextStyle(
                            fontSize: 18, fontWeight: FontWeight.w800)),
                    const SizedBox(height: 4),
                    Text('Making everyday work easier.',
                        style: TextStyle(color: context.muted)),
                    const SizedBox(height: 8),
                    const Text('nexasoftwarehub.pages.dev',
                        style: TextStyle(
                            color: NexaColors.primary,
                            fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: () => showReportDialog(context, s),
            icon: const Icon(Icons.bug_report),
            label: const Text('Report a problem'),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: () async {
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
            icon: const Icon(Icons.system_update),
            label: const Text('Check for update'),
          ),
          const SizedBox(height: 26),
          Center(
            child: Text(
              '© Md. Rakib Hossain / Nexa Software Hub\nOpen source under the MIT licence.',
              textAlign: TextAlign.center,
              style: TextStyle(color: context.muted, fontSize: 12.5, height: 1.5),
            ),
          ),
        ],
      ),
    );
  }
}
