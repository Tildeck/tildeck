import 'package:flutter/material.dart';

import '../theme.dart';

class ChoiceCard extends StatelessWidget {
  const ChoiceCard({
    super.key,
    required this.icon,
    required this.title,
    required this.help,
    required this.onTap,
    this.color,
    this.done = false,
    this.main = false,
  });

  final IconData icon;
  final String title;
  final String help;

  final VoidCallback? onTap;

  final Color? color;

  final bool done;

  final bool main;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final off = onTap == null;
    final accent = done
        ? c.success
        : off
        ? c.muted
        : color ?? c.brand;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: c.panel,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: main ? BorderSide(color: c.brand, width: 1.6) : BorderSide(color: c.cardLine),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(done ? Icons.check_rounded : icon, color: accent),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16, color: off ? c.muted : null),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        help,
                        style: TextStyle(color: c.muted, fontSize: context.shape.text(13.5), height: 1.4),
                      ),
                    ],
                  ),
                ),
                if (!off) ...[const SizedBox(width: 8), Icon(Icons.chevron_right_rounded, color: c.muted)],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
