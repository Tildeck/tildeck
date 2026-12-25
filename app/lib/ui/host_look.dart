import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/host_os.dart';
import '../theme.dart';
import '../vault/models.dart';
import 'host_avatar.dart';

class HostLook extends StatelessWidget {
  const HostLook({
    super.key,
    required this.os,
    required this.tint,
    required this.serial,
    required this.telnet,
    required this.ssh,
    required this.onOs,
    required this.onTint,
  });

  final HostOs? os;
  final HostTint? tint;
  final bool serial;
  final bool telnet;

  final bool ssh;
  final ValueChanged<HostOs?> onOs;
  final ValueChanged<HostTint?> onTint;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    String name(HostTint? tint) => switch (tint) {
      null => t.tintNone,
      HostTint.teal => t.tintTeal,
      HostTint.blue => t.tintBlue,
      HostTint.green => t.tintGreen,
      HostTint.amber => t.tintAmber,
      HostTint.orange => t.tintOrange,
      HostTint.red => t.tintRed,
      HostTint.pink => t.tintPink,
      HostTint.slate => t.tintSlate,
    };
    Widget swatch(HostTint? value) {
      final on = value == tint;
      final color = hostTintColors[value];
      return Tooltip(
        message: name(value),
        child: Semantics(
          selected: on,
          button: true,
          label: name(value),
          child: InkResponse(
            key: ValueKey('tint-${value?.name ?? 'none'}'),
            radius: 18,
            onTap: () => onTint(value),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: 26,
              height: 26,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: color,
                border: Border.all(
                  color: on ? c.ink : (color == null ? c.line : Colors.transparent),
                  width: on ? 2 : 1,
                ),
              ),
              child: color == null
                  ? Icon(Icons.format_color_reset_outlined, size: 15, color: c.muted)
                  : on
                  ? const Icon(Icons.check_rounded, size: 16, color: Colors.white)
                  : null,
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          t.hostLookLabel,
          style: TextStyle(color: c.muted, fontSize: 12.5, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            HostAvatar(
              key: const ValueKey('hostLookPreview'),
              os: os,
              tint: tint,
              serial: serial,
              telnet: telnet,
              size: 44,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [swatch(null), for (final value in HostTint.values) swatch(value)],
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        DropdownButtonFormField<HostOs?>(
          key: const ValueKey('hostOs'),
          initialValue: os,
          isExpanded: true,
          decoration: InputDecoration(labelText: t.hostOsLabel, contentPadding: context.shape.choicePadding),
          items: [
            DropdownMenuItem(value: null, child: Text(ssh ? t.hostOsDetect : t.noneOption)),
            for (final value in HostOs.values)
              DropdownMenuItem(
                value: value,
                child: Row(
                  children: [
                    HostAvatar(os: value, size: 22),
                    const SizedBox(width: 10),
                    Text(value.title),
                  ],
                ),
              ),
          ],
          onChanged: onOs,
        ),
      ],
    );
  }
}
