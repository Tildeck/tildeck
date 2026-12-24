import 'package:flutter/material.dart';

import '../theme.dart';

typedef VaultSection = ({String key, IconData icon, String label, VoidCallback open});

class VaultSections extends StatelessWidget {
  const VaultSections({super.key, required this.sections});

  final List<VaultSection> sections;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        spacing: 8,
        children: [
          for (final section in sections)
            ActionChip(
              key: ValueKey(section.key),
              avatar: Icon(section.icon, size: 18, color: c.brand),
              label: Text(section.label, style: const TextStyle(fontWeight: FontWeight.w600)),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
              onPressed: section.open,
            ),
        ],
      ),
    );
  }
}
