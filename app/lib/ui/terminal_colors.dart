import 'package:flutter/material.dart';
import 'package:xterm/xterm.dart' show TerminalTheme;

import '../theme.dart';

TildeckColors colorsOfTerminal(TerminalTheme theme, {bool phone = false}) {
  final ground = theme.background;
  final brightness = ThemeData.estimateBrightnessForColor(ground);
  final base = TildeckColors.of(ThemePalette.tildeck, brightness);
  final strongest = brightness == Brightness.dark ? Colors.white : Colors.black;
  final front = phone ? Color.lerp(theme.foreground, strongest, 0.5)! : theme.foreground;
  Color ink(double strength) => Color.alphaBlend(front.withValues(alpha: strength), ground);
  final colors = TildeckColors(
    page: ground,
    surface: ground,
    raised: ink(0.08),
    line: ink(0.2),
    tint: Color.alphaBlend(base.brand.withValues(alpha: 0.2), ground),
    ink: front,
    muted: ink(0.75),
    brand: base.brand,
    brandBright: base.brandBright,
    brandContrast: base.brandContrast,
    success: base.success,
    danger: base.danger,
    desk: ground,
    deskInk: front,
    deskMuted: ink(0.75),
    deskBright: base.brandBright,
    shadow: base.shadow,
  );
  return phone ? colors.onPhone : colors;
}

class InTerminalColors extends StatefulWidget {
  const InTerminalColors({super.key, required this.theme, required this.child});

  final TerminalTheme? theme;
  final Widget child;

  @override
  State<InTerminalColors> createState() => _InTerminalColorsState();
}

class _InTerminalColorsState extends State<InTerminalColors> {
  LookShape? _shape;
  ThemeData? _theme;

  ThemeData? _build(LookShape shape) {
    final terminal = widget.theme;
    if (terminal == null) return null;
    return themeOf(
      colorsOfTerminal(terminal, phone: shape.phone),
      ThemeData.estimateBrightnessForColor(terminal.background),
      shape,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final shape = context.shape;
    if (shape == _shape) return;
    _shape = shape;
    _theme = _build(shape);
  }

  @override
  void didUpdateWidget(InTerminalColors old) {
    super.didUpdateWidget(old);
    if (old.theme != widget.theme) _theme = _build(context.shape);
  }

  @override
  Widget build(BuildContext context) => Theme(data: _theme ?? Theme.of(context), child: widget.child);
}
