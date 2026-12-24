import 'package:flutter/material.dart';

import '../logo.dart';
import '../theme.dart';

class VaultScreen extends StatelessWidget {
  const VaultScreen({super.key, required this.title, this.intro, this.onBack, required this.children});

  final String title;
  final String? intro;

  final VoidCallback? onBack;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: onBack == null
          ? null
          : AppBar(
              backgroundColor: Colors.transparent,
              foregroundColor: c.ink,
              elevation: 0,
              scrolledUnderElevation: 0,
              leading: BackButton(key: const ValueKey('back'), onPressed: onBack),
            ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.all(28),
              children: [
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TildeckLogo(tile: c.brand, stroke: c.brandContrast, size: 48),
                ),
                const SizedBox(height: 20),
                Text(title, style: text.headlineMedium?.copyWith(fontWeight: FontWeight.w800, height: 1.15)),
                if (intro != null) ...[
                  const SizedBox(height: 10),
                  Text(intro!, style: text.bodyLarge?.copyWith(color: c.muted, height: 1.5)),
                ],
                const SizedBox(height: 22),
                ...children,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class ErrorLine extends StatelessWidget {
  const ErrorLine(this.message, {super.key});

  final String? message;

  @override
  Widget build(BuildContext context) => message == null
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(top: 14),
          child: Semantics(
            liveRegion: true,
            child: Text(message!, style: TextStyle(color: context.colors.danger, height: 1.4)),
          ),
        );
}

class NoticeBox extends StatelessWidget {
  const NoticeBox({super.key, required this.icon, required this.color, required this.text});

  final IconData icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: color.withValues(alpha: 0.4)),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: color),
        const SizedBox(width: 10),
        Expanded(
          child: Text(text, style: TextStyle(color: context.colors.ink, height: 1.4)),
        ),
      ],
    ),
  );
}
