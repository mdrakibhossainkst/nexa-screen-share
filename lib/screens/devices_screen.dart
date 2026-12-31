import 'package:flutter/material.dart';

import '../services/app_services.dart';
import '../theme.dart';
import '../widgets/common.dart';

class DevicesScreen extends StatelessWidget {
  final AppServices services;
  const DevicesScreen({super.key, required this.services});

  @override
  Widget build(BuildContext context) {
    final s = services;
    return ListenableBuilder(
      listenable: Listenable.merge([s.discovery, s.store, s.session]),
      builder: (context, _) {
        final nearby = s.discovery.devices;
        return Scaffold(
          appBar: AppBar(title: const Text('Devices')),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(18, 8, 18, 28),
            children: [
              const SectionTitle(title: 'On this network'),
              const SizedBox(height: 12),
              if (nearby.isEmpty)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Text(
                      'No device is open on this network right now. '
                      'Open Nexa Screen Share on the other device.',
                      style: TextStyle(color: context.muted),
                    ),
                  ),
                )
              else
                ...nearby.map((d) => Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Card(
                        child: ListTile(
                          contentPadding: const EdgeInsets.all(14),
                          leading: Container(
                            width: 50,
                            height: 50,
                            decoration: BoxDecoration(
                              color: context.card2,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Icon(platformIcon(d.platform),
                                color: NexaColors.primary, size: 27),
                          ),
                          title: Text(d.name,
                              style:
                                  const TextStyle(fontWeight: FontWeight.w700)),
                          subtitle: Row(
                            children: [
                              const GreenDot(),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  s.store.isTrusted(d.deviceId)
                                      ? 'Trusted • Auto connect'
                                      : d.platformLabel,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                          trailing: FilledButton(
                            style: FilledButton.styleFrom(
                                minimumSize: const Size(0, 42)),
                            onPressed: () => s.session.connectTo(d),
                            child: const Text('Connect'),
                          ),
                        ),
                      ),
                    )),
              const SizedBox(height: 22),
              const SectionTitle(title: 'Trusted devices'),
              const SizedBox(height: 12),
              if (s.store.trusted.isEmpty)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Text(
                      'Trusted devices connect without accept. '
                      'The first connection always asks.',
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
                          subtitle: Text(
                            nearby.any((d) =>
                                    d.deviceId == s.store.trusted[i].deviceId)
                                ? 'Online now'
                                : 'Not on this network now',
                          ),
                          trailing: IconButton(
                            icon: const Icon(Icons.delete_outline,
                                color: NexaColors.red),
                            tooltip: 'Remove trust',
                            onPressed: () =>
                                s.store.removeTrusted(s.store.trusted[i].deviceId),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
