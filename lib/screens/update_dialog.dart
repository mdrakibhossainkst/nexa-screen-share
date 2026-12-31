import 'package:flutter/material.dart';

import '../services/app_services.dart';
import '../services/discovery.dart' show appVersion;
import '../theme.dart';
import '../widgets/common.dart';

/// Own-logo update popup: download inside the app with progress, then install.
Future<void> showUpdateDialog(BuildContext context, AppServices s) async {
  final info = s.update.available;
  if (info == null) return;
  await showDialog(
    context: context,
    barrierDismissible: !s.update.downloading,
    builder: (context) => ListenableBuilder(
      listenable: s.update,
      builder: (context, _) => AlertDialog(
        title: const Row(
          children: [
            AppLogo(size: 40),
            SizedBox(width: 12),
            Expanded(child: Text('Update available')),
          ],
        ),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Nexa Screen Share ${info.version} is ready. '
                'You are on $appVersion.',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              if (info.notes.trim().isNotEmpty) ...[
                const SizedBox(height: 12),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 180),
                  child: SingleChildScrollView(
                    child: Text(info.notes.trim(),
                        style: TextStyle(color: context.muted)),
                  ),
                ),
              ],
              if (s.update.downloading) ...[
                const SizedBox(height: 18),
                LinearProgressIndicator(
                  value: s.update.downloadProgress > 0
                      ? s.update.downloadProgress
                      : null,
                  color: NexaColors.primary,
                  backgroundColor: context.card2,
                  minHeight: 8,
                  borderRadius: BorderRadius.circular(99),
                ),
                const SizedBox(height: 8),
                Text(
                    'Downloading… ${(s.update.downloadProgress * 100).toStringAsFixed(0)}%',
                    style: TextStyle(color: context.muted)),
              ],
              if (s.update.error != null) ...[
                const SizedBox(height: 12),
                Text(s.update.error!,
                    style: const TextStyle(color: NexaColors.red)),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: s.update.downloading
                ? null
                : () => Navigator.pop(context),
            child: const Text('Later'),
          ),
          FilledButton.icon(
            style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
            onPressed: s.update.downloading
                ? null
                : () async {
                    final ok = await s.update.downloadAndInstall();
                    if (!context.mounted) return;
                    if (ok) {
                      Navigator.pop(context);
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                            content: Text(
                                'Download finished. Follow the install steps.')),
                      );
                    }
                  },
            icon: const Icon(Icons.download),
            label: Text(s.update.downloading ? 'Downloading…' : 'Update now'),
          ),
        ],
      ),
    ),
  );
}
