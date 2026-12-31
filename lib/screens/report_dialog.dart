import 'package:flutter/material.dart';

import '../services/app_services.dart';
import '../theme.dart';

Future<void> showReportDialog(BuildContext context, AppServices s) async {
  final messageController = TextEditingController();
  final contactController = TextEditingController();
  var sending = false;
  await showDialog(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.bug_report, color: NexaColors.primary),
            SizedBox(width: 10),
            Text('Report a problem'),
          ],
        ),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: messageController,
                maxLines: 5,
                autofocus: true,
                decoration: const InputDecoration(
                  hintText: 'What happened? Write the problem here…',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: contactController,
                decoration: const InputDecoration(
                  hintText: 'Your email or phone (optional)',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: sending ? null : () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(0, 46)),
            onPressed: sending
                ? null
                : () async {
                    final message = messageController.text.trim();
                    if (message.isEmpty) return;
                    setState(() => sending = true);
                    final ok = await s.notices
                        .reportProblem(message, contactController.text.trim());
                    if (!context.mounted) return;
                    Navigator.pop(context);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(ok
                            ? 'Thank you. Your report was sent. When it is '
                                'fixed, this device will get a notification.'
                            : 'Could not send the report. Check your '
                                'internet and try again.'),
                      ),
                    );
                  },
            child: Text(sending ? 'Sending…' : 'Send report'),
          ),
        ],
      ),
    ),
  );
}
