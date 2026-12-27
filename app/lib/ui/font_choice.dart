import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../terminal/terminal_options.dart';
import '../theme.dart';
import 'name_dialog.dart';

class FontChoice extends StatefulWidget {
  const FontChoice({super.key, required this.value, required this.onChanged, required this.builder});

  final String? value;
  final ValueChanged<String?> onChanged;
  final Widget Function(List<TerminalFont> fonts, ValueChanged<String?> choose) builder;

  @override
  State<FontChoice> createState() => _FontChoiceState();
}

class _FontChoiceState extends State<FontChoice> {
  static const _another = 'font:another';

  int _answers = 0;

  Future<void> _choose(String? family) async {
    if (family != _another) return widget.onChanged(family);
    final t = AppLocalizations.of(context);
    final listed = [for (final font in terminalFonts()) font.family].contains(widget.value);
    final named = await showNameDialog(
      context,
      title: t.anotherFontTitle,
      label: t.anotherFontName,
      initial: listed ? '' : widget.value ?? '',
      help: t.anotherFontHelp,
    );
    if (!mounted) return;
    setState(() => _answers++);
    if (named != null) widget.onChanged(named);
  }

  @override
  Widget build(BuildContext context) {
    final fonts = terminalFonts();
    final current = widget.value;
    return KeyedSubtree(
      key: ValueKey(_answers),
      child: widget.builder([
        ...fonts,
        if (current != null && !fonts.any((font) => font.family == current))
          (family: current, label: fontLabel(current)),
        if (defaultTargetPlatform == TargetPlatform.windows)
          (family: _another, label: AppLocalizations.of(context).anotherFont),
      ], _choose),
    );
  }
}

class FontDropdown extends StatelessWidget {
  const FontDropdown({super.key, required this.value, required this.onChanged});

  final String value;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) => FontChoice(
    value: value,
    onChanged: (family) => onChanged!(family!),
    builder: (fonts, choose) => DropdownButtonFormField<String>(
      key: const ValueKey('terminalFont'),
      initialValue: value,
      isExpanded: true,
      decoration: InputDecoration(contentPadding: context.shape.choicePadding),
      items: [
        for (final font in fonts)
          DropdownMenuItem(
            value: font.family,
            child: Text(
              font.label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontFamily: font.family, fontFamilyFallback: const ['Heebo']),
            ),
          ),
      ],
      onChanged: onChanged == null ? null : choose,
    ),
  );
}
