import 'dart:io';

import 'package:xterm/xterm.dart';

import '../vault/models.dart';
import 'key_bar_layout.dart';
import 'keyword_highlighter.dart';

enum BellMode { none, visual, sound }

enum ArrowSpeed {
  slow(0.5),
  normal(1),
  fast(2);

  const ArrowSpeed(this.factor);

  final double factor;
}

typedef TerminalFont = ({String family, String label});

const bundledFonts = <TerminalFont>[
  (family: 'JetBrainsMono', label: 'JetBrains Mono'),
  (family: 'FiraCode', label: 'Fira Code'),
  (family: 'SourceCodePro', label: 'Source Code Pro'),
  (family: 'UbuntuMono', label: 'Ubuntu Mono'),
  (family: 'DejaVuSansMono', label: 'DejaVu Sans Mono'),
  (family: 'MesloLGS', label: 'Meslo LG S'),
  (family: 'CascadiaCode', label: 'Cascadia Code'),
];

List<TerminalFont> terminalFonts({bool? windows, bool? android}) => [
  ...bundledFonts,
  if (windows ?? Platform.isWindows) ...[
    (family: 'Cascadia Mono', label: 'Cascadia Mono'),
    (family: 'Consolas', label: 'Consolas'),
    (family: 'Courier New', label: 'Courier New'),
  ],
  if (android ?? Platform.isAndroid) (family: 'monospace', label: 'Droid Sans Mono'),
];

String fontLabel(String family) =>
    [
      for (final font in terminalFonts(windows: true, android: true))
        if (font.family == family) font.label,
    ].firstOrNull ??
    family;

const scrollbackChoices = [1000, 5000, 10000, 50000];
const minLineHeight = 1.0, maxLineHeight = 1.6;

/// The terminal's look and behavior from the vault's preferences, with the
/// defaults for what is not chosen, and only valid values: preferences
/// sync from other devices and versions.
class TerminalOptions {
  const TerminalOptions({
    this.fontFamily = 'JetBrainsMono',
    this.lineHeight = 1.2,
    this.cursor = TerminalCursorType.block,
    this.bell = BellMode.visual,
    this.scrollback = 10000,
    this.copyOnSelect = false,
    this.autoReconnect = true,
    this.keywords = const KeywordRules(),
    this.autocomplete = true,
    this.inputLine = false,
    this.rightClickPaste = true,
    this.confirmMultilinePaste = true,
    this.programClipboard = true,
    this.gestureArrows = true,
    this.gestureDoubleTapTab = true,
    this.gestureTwoFingers = true,
    this.gestureThreeFingers = true,
    this.arrowSpeed = ArrowSpeed.normal,
    this.keyBar,
    this.volumeUp,
    this.volumeDown,
    this.shake,
  });

  factory TerminalOptions.of(PreferencesEntry prefs, {String? font}) {
    final lineHeight = prefs.lineHeight;
    return TerminalOptions(
      fontFamily: font ?? prefs.fontFamily ?? 'JetBrainsMono',
      lineHeight: lineHeight == null || lineHeight < minLineHeight || lineHeight > maxLineHeight ? 1.2 : lineHeight,
      cursor: switch (prefs.cursorStyle) {
        'underline' => TerminalCursorType.underline,
        'bar' => TerminalCursorType.verticalBar,
        _ => TerminalCursorType.block,
      },
      bell: BellMode.values.where((b) => b.name == prefs.bell).firstOrNull ?? BellMode.visual,
      scrollback: scrollbackChoices.contains(prefs.scrollback) ? prefs.scrollback! : 10000,
      copyOnSelect: prefs.copyOnSelect ?? false,
      autoReconnect: prefs.autoReconnect ?? true,
      keywords: prefs.highlight == false
          ? null
          : KeywordRules(
              errors: prefs.highlightErrors ?? KeywordRules.defaultErrors,
              warnings: prefs.highlightWarnings ?? KeywordRules.defaultWarnings,
              success: prefs.highlightSuccess ?? KeywordRules.defaultSuccess,
            ),
      autocomplete: prefs.autocomplete ?? true,
      inputLine: prefs.inputLine ?? false,
      rightClickPaste: prefs.rightClickPaste ?? true,
      confirmMultilinePaste: prefs.confirmMultilinePaste ?? true,
      programClipboard: prefs.programClipboard ?? true,
      gestureArrows: prefs.gestureArrows ?? true,
      gestureDoubleTapTab: prefs.gestureDoubleTapTab ?? true,
      gestureTwoFingers: prefs.gestureTwoFingers ?? true,
      gestureThreeFingers: prefs.gestureThreeFingers ?? true,
      arrowSpeed: ArrowSpeed.values.asNameMap()[prefs.arrowSpeed] ?? ArrowSpeed.normal,
      keyBar: KeyBarLayout.fromJson(prefs.keyBar),
      volumeUp: BarKey.parse(prefs.volumeUpKey ?? ''),
      volumeDown: BarKey.parse(prefs.volumeDownKey ?? ''),
      shake: BarKey.parse(prefs.shakeKey ?? ''),
    );
  }

  final String fontFamily;
  final double lineHeight;
  final TerminalCursorType cursor;
  final BellMode bell;
  final int scrollback;
  final bool copyOnSelect;

  final bool autoReconnect;

  /// The words that stand out; null marks none.
  final KeywordRules? keywords;
  final bool autocomplete;
  final bool inputLine;
  final bool rightClickPaste;
  final bool confirmMultilinePaste;
  final bool programClipboard;
  final bool gestureArrows;
  final bool gestureDoubleTapTab;
  final bool gestureTwoFingers;
  final bool gestureThreeFingers;
  final ArrowSpeed arrowSpeed;
  final KeyBarLayout? keyBar;
  final BarKey? volumeUp;
  final BarKey? volumeDown;
  final BarKey? shake;

  List<String> get fontFallback => [if (fontFamily != 'JetBrainsMono') 'JetBrainsMono', 'SymbolsNerdFontMono'];
}

const reconnectDelays = [
  Duration(seconds: 2),
  Duration(seconds: 5),
  Duration(seconds: 10),
  Duration(seconds: 20),
  Duration(seconds: 30),
];

const steadyConnection = Duration(seconds: 30);
