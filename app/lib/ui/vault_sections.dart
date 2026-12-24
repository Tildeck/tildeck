import 'package:flutter/material.dart';

import '../theme.dart';

typedef VaultSection = ({String key, IconData icon, String label, VoidCallback open});

class VaultSections extends StatelessWidget {
  const VaultSections({super.key, required this.sections});

  final List<VaultSection> sections;

  static const _columns = 3;
  static const _gap = 10.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final width = (box.maxWidth - _gap * (_columns - 1)) / _columns;
      return Wrap(
        spacing: _gap,
        runSpacing: _gap,
        children: [
          for (final section in sections)
            SizedBox(
              width: width.floorToDouble(),
              child: _Tile(section: section),
            ),
        ],
      );
    },
  );
}

class _Tile extends StatelessWidget {
  const _Tile({required this.section});

  final VaultSection section;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: c.raised,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: c.line),
      ),
      child: InkWell(
        key: ValueKey(section.key),
        borderRadius: BorderRadius.circular(12),
        onTap: section.open,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
          child: Column(
            children: [
              Icon(section.icon, size: 22, color: c.brand),
              const SizedBox(height: 6),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(section.label, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
