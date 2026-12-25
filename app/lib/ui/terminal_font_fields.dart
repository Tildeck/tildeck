import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../terminal/terminal_options.dart';
import '../terminal/terminal_themes.dart';
import '../vault/host_settings.dart';
import 'choice_field.dart';
import 'font_choice.dart';

class TerminalFontFields extends StatelessWidget {
  const TerminalFontFields({
    super.key,
    required this.font,
    required this.size,
    this.inheritedFont,
    this.inheritedSize,
    required this.onFont,
    required this.onSize,
  });

  final String? font;
  final double? size;
  final Inherited<String>? inheritedFont;
  final Inherited<double>? inheritedSize;
  final ValueChanged<String?> onFont;
  final ValueChanged<double?> onSize;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final fontField = FontChoice(
      value: font,
      onChanged: onFont,
      builder: (fonts, choose) => ChoiceField(
        fieldKey: const ValueKey('terminalFont'),
        label: t.terminalFontLabel,
        value: font,
        options: {for (final f in fonts) f.family: f.label},
        emptyLabel: t.themeOfSettings,
        inherited: switch (inheritedFont) {
          null => null,
          final from => t.choiceFromGroup(fontLabel(from.value), from.group),
        },
        onChanged: choose,
      ),
    );
    final sizeField = ChoiceField(
      fieldKey: const ValueKey('terminalFontSize'),
      label: t.fontSizeLabel,
      value: _id(size),
      options: {for (var s = minFontSize; s <= maxFontSize; s++) _id(s)!: _id(s)!},
      emptyLabel: t.themeOfSettings,
      inherited: switch (inheritedSize) {
        null => null,
        final from => t.choiceFromGroup(_id(from.value)!, from.group),
      },
      onChanged: (id) => onSize(id == null ? null : double.parse(id)),
    );
    return LayoutBuilder(
      builder: (context, box) => box.maxWidth < 440
          ? Column(children: [fontField, const SizedBox(height: 14), sizeField])
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 3, child: fontField),
                const SizedBox(width: 12),
                Expanded(flex: 2, child: sizeField),
              ],
            ),
    );
  }

  static String? _id(double? size) => size == null ? null : '${size.clamp(minFontSize, maxFontSize).round()}';
}
