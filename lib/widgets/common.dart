import 'package:flutter/material.dart';

import '../theme.dart';

class AppLogo extends StatelessWidget {
  final double size;
  const AppLogo({super.key, this.size = 44});
  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.24),
      child: Image.asset('assets/logo.png', width: size, height: size),
    );
  }
}

class AppHeader extends StatelessWidget {
  final Widget? trailing;
  const AppHeader({super.key, this.trailing});
  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const AppLogo(size: 46),
        const SizedBox(width: 12),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Nexa',
                style: TextStyle(
                    fontSize: 21,
                    fontWeight: FontWeight.w800,
                    height: 1.05,
                    color: Theme.of(context).colorScheme.onSurface)),
            Text('Screen Share',
                style: TextStyle(fontSize: 13.5, color: context.muted)),
          ],
        ),
        const Spacer(),
        if (trailing != null) trailing!,
      ],
    );
  }
}

class InfoBadge extends StatelessWidget {
  final IconData icon;
  final String label;
  const InfoBadge({super.key, required this.icon, required this.label});
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: Theme.of(context).cardTheme.color,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: context.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 17, color: NexaColors.primary),
          const SizedBox(width: 7),
          Text(label,
              style:
                  const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }
}

class GreenDot extends StatelessWidget {
  const GreenDot({super.key});
  @override
  Widget build(BuildContext context) => Container(
        width: 9,
        height: 9,
        decoration: const BoxDecoration(
            color: NexaColors.green, shape: BoxShape.circle),
      );
}

IconData platformIcon(String platform) => switch (platform) {
      'android' => Icons.smartphone,
      'windows' => Icons.desktop_windows,
      'macos' => Icons.laptop_mac,
      _ => Icons.devices,
    };

class SectionTitle extends StatelessWidget {
  final String title;
  final String? trailing;
  const SectionTitle({super.key, required this.title, this.trailing});
  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(title,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        const Spacer(),
        if (trailing != null)
          Text(trailing!, style: TextStyle(color: context.muted, fontSize: 13)),
      ],
    );
  }
}
