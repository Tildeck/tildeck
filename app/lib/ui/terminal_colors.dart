import 'package:flutter/material.dart';
import 'package:xterm/xterm.dart' show TerminalTheme;

import '../theme.dart';

TildeckColors colorsOfTerminal(TerminalTheme theme) {
  final ground = theme.background;
  final base = TildeckColors.of(ThemePalette.tildeck, ThemeData.estimateBrightnessForColor(ground));
  Color ink(double strength) => Color.alphaBlend(theme.foreground.withValues(alpha: strength), ground);
  return TildeckColors(
    page: ground,
    surface: ground,
    raised: ink(0.08),
    line: ink(0.2),
    tint: Color.alphaBlend(base.brand.withValues(alpha: 0.2), ground),
    ink: theme.foreground,
    muted: ink(0.75),
    brand: base.brand,
    brandBright: base.brandBright,
    brandContrast: base.brandContrast,
    success: base.success,
    danger: base.danger,
    desk: ground,
    deskInk: theme.foreground,
    deskMuted: ink(0.75),
    deskBright: base.brandBright,
    shadow: base.shadow,
  );
}

class InTerminalColors extends StatefulWidget {
  const InTerminalColors({super.key, required this.theme, required this.child});

  final TerminalTheme theme;
  final Widget child;

  @override
  State<InTerminalColors> createState() => _InTerminalColorsState();
}

class _InTerminalColorsState extends State<InTerminalColors> {
  late ThemeData _theme;

  ThemeData _build() => themeOf(
    colorsOfTerminal(widget.theme),
    ThemeData.estimateBrightnessForColor(widget.theme.background),
    context.shape,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _theme = _build();
  }

  @override
  void didUpdateWidget(InTerminalColors old) {
    super.didUpdateWidget(old);
    if (old.theme != widget.theme) _theme = _build();
  }

  @override
  Widget build(BuildContext context) => Theme(data: _theme, child: widget.child);
}
