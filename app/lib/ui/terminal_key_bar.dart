import 'dart:async';

import 'package:flutter/material.dart';
import 'package:xterm/xterm.dart' show ArrowDrag, TerminalKey;

import '../l10n/app_localizations.dart';
import '../terminal/key_bar_layout.dart';
import '../terminal/sticky_modifiers.dart';
import '../theme.dart';

IconData keyActionIcon(KeyAction action) => switch (action) {
  KeyAction.snippets => Icons.code_rounded,
  KeyAction.history => Icons.history_rounded,
  KeyAction.paste => Icons.content_paste_rounded,
  KeyAction.attach => Icons.attach_file_rounded,
  KeyAction.password => Icons.password_rounded,
  KeyAction.appearance => Icons.format_size_rounded,
  KeyAction.clear => Icons.cleaning_services_outlined,
};

String keyActionName(AppLocalizations t, KeyAction action) => switch (action) {
  KeyAction.snippets => t.snippetsTitle,
  KeyAction.history => t.commandsTitle,
  KeyAction.paste => t.paste,
  KeyAction.attach => t.attachFiles,
  KeyAction.password => t.savedPasswords,
  KeyAction.appearance => t.terminalSettingsTitle,
  KeyAction.clear => t.clearTerminal,
};

typedef ArrowSlide = ({double speed, ValueChanged<TerminalKey> onKey});

class TerminalKeyBar extends StatelessWidget {
  const TerminalKeyBar({
    super.key,
    required this.layout,
    required this.modifiers,
    required this.actions,
    required this.keypadShown,
    required this.onKey,
    required this.onKeypad,
    required this.onHideKeyboard,
    this.arrowSlide,
  });

  final KeyBarLayout layout;
  final StickyModifiers modifiers;
  final Set<KeyAction> actions;
  final bool keypadShown;
  final ValueChanged<BarKey> onKey;
  final VoidCallback onKeypad;
  final VoidCallback onHideKeyboard;
  final ArrowSlide? arrowSlide;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final groups = [
      for (final group in layout.shown)
        [
          for (final id in group.keys)
            if (BarKey.parse(id) case final key? when key.action == null || actions.contains(key.action)) key,
        ],
    ].where((keys) => keys.isNotEmpty).toList();
    return Material(
      key: const ValueKey('keyBar'),
      color: context.shape.phone ? c.page : c.surface,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: c.line)),
        ),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Row(
            children: [
              _EndButton(
                key: const ValueKey('keypadToggle'),
                icon: keypadShown ? Icons.keyboard_rounded : Icons.apps_rounded,
                name: keypadShown ? t.showKeyboard : t.showKeypad,
                onTap: onKeypad,
              ),
              VerticalDivider(width: 1, indent: 8, endIndent: 8, color: c.line),
              Expanded(
                child: ListenableBuilder(
                  listenable: modifiers,
                  builder: (context, _) => SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                    child: Row(
                      children: [
                        for (final (i, group) in groups.indexed) ...[
                          if (i > 0) const SizedBox(width: 6),
                          for (final key in group)
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 1.5),
                              child: KeyButton(
                                value: key,
                                latch: _latchOf(key, modifiers),
                                arrowSlide: arrowSlide,
                                onTap: () => onKey(key),
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              VerticalDivider(width: 1, indent: 8, endIndent: 8, color: c.line),
              _EndButton(
                key: const ValueKey('hideKeyboard'),
                icon: Icons.keyboard_hide_outlined,
                name: t.hideKeyboard,
                onTap: onHideKeyboard,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Latch _latchOf(BarKey key, StickyModifiers modifiers) => switch (key.sticky) {
  StickyKey.ctrl => modifiers.ctrl,
  StickyKey.alt => modifiers.alt,
  null => Latch.off,
};

class _EndButton extends StatelessWidget {
  const _EndButton({super.key, required this.icon, required this.name, required this.onTap});

  final IconData icon;
  final String name;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: name,
    child: InkWell(
      canRequestFocus: false,
      onTap: onTap,
      child: SizedBox(width: 42, height: 52, child: Icon(icon, size: 22, color: context.colors.muted)),
    ),
  );
}

class KeyButton extends StatefulWidget {
  const KeyButton({
    super.key,
    required this.value,
    required this.onTap,
    this.latch = Latch.off,
    this.compact = false,
    this.keyPrefix = 'key',
    this.arrowSlide,
  });

  final BarKey value;
  final VoidCallback onTap;
  final Latch latch;
  final bool compact;
  final String keyPrefix;
  final ArrowSlide? arrowSlide;

  @override
  State<KeyButton> createState() => _KeyButtonState();
}

class _KeyButtonState extends State<KeyButton> {
  Timer? _repeat;
  ArrowDrag? _slide;
  var _touchedAt = Offset.zero;

  void _stop() {
    _repeat?.cancel();
    _repeat = null;
    _slide?.stop();
    _slide = null;
  }

  void _start() {
    final speed = widget.value.isArrow ? widget.arrowSlide?.speed ?? 1 : 1;
    widget.onTap();
    _repeat = Timer.periodic(const Duration(milliseconds: 60) * (1 / speed), (_) => widget.onTap());
  }

  void _moved(PointerMoveEvent event) {
    final arrows = widget.arrowSlide;
    if (arrows == null || !widget.value.isArrow || (_repeat == null && _slide == null)) return;
    final slid = event.position - _touchedAt;
    if (_slide == null && !ArrowDrag.isDrag(slid)) return;
    _repeat?.cancel();
    _repeat = null;
    (_slide ??= ArrowDrag(arrows.onKey, speed: arrows.speed)).update(slid);
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final key = widget.value;
    final action = key.action;
    final name = action == null ? key.label : keyActionName(t, action);
    final held = widget.latch != Latch.off;
    final locked = widget.latch == Latch.locked;
    final ink = locked
        ? c.brandContrast
        : held
        ? c.brand
        : c.ink;
    final button = Listener(
      onPointerDown: (event) => _touchedAt = event.position,
      onPointerMove: _moved,
      onPointerUp: (_) => _stop(),
      onPointerCancel: (_) => _stop(),
      child: Material(
        color: locked
            ? c.brand
            : held
            ? c.brand.withValues(alpha: 0.18)
            : context.shape.phone
            ? c.fill
            : c.raised,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: context.shape.phone && !held ? BorderSide.none : BorderSide(color: held ? c.brand : c.line),
        ),
        child: InkWell(
          key: ValueKey('${widget.keyPrefix}-${key.id}'),
          canRequestFocus: false,
          customBorder: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          onTap: widget.onTap,
          onLongPress: key.repeats ? _start : null,
          child: Container(
            constraints: BoxConstraints(minWidth: widget.compact ? 0 : 38),
            height: 40,
            padding: EdgeInsets.symmetric(horizontal: widget.compact ? 2 : 7),
            child: action != null
                ? Icon(keyActionIcon(action), size: 19, color: ink)
                : FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      name.length > 14 ? '${name.substring(0, 13)}\u2026' : name,
                      maxLines: 1,
                      textDirection: TextDirection.ltr,
                      style: TextStyle(
                        fontFamily: 'JetBrainsMono',
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        decoration: locked ? TextDecoration.underline : null,
                        decorationColor: ink,
                        color: ink,
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
    return Semantics(
      label: name,
      toggled: key.sticky == null ? null : held,
      button: true,
      excludeSemantics: true,
      onTap: widget.onTap,
      child: action == null ? button : Tooltip(message: name, child: button),
    );
  }
}

class TerminalKeypad extends StatefulWidget {
  const TerminalKeypad({super.key, required this.modifiers, required this.onKey, this.arrowSlide, this.fills = false});

  final StickyModifiers modifiers;
  final ValueChanged<BarKey> onKey;
  final ArrowSlide? arrowSlide;
  final bool fills;

  @override
  State<TerminalKeypad> createState() => _TerminalKeypadState();
}

enum _KeypadPage { keys, control, symbols }

class _TerminalKeypadState extends State<TerminalKeypad> {
  var _page = _KeypadPage.keys;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final rows = switch (_page) {
      _KeypadPage.keys => Keypad.keys,
      _KeypadPage.control => Keypad.control,
      _KeypadPage.symbols => Keypad.symbols,
    };
    Widget tab(_KeypadPage page, String label) => Expanded(
      child: InkWell(
        key: ValueKey('keypad-${page.name}'),
        canRequestFocus: false,
        onTap: () => setState(() => _page = page),
        child: Container(
          height: 38,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: page == _page ? c.brand : Colors.transparent, width: 2)),
          ),
          child: Text(
            label,
            style: TextStyle(fontWeight: FontWeight.w700, color: page == _page ? c.brand : c.muted),
          ),
        ),
      ),
    );
    final grid = _grid(rows);
    return Material(
      key: const ValueKey('keypad'),
      color: context.shape.phone ? c.page : c.surface,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              tab(_KeypadPage.keys, t.keypadKeys),
              tab(_KeypadPage.control, 'Ctrl'),
              tab(_KeypadPage.symbols, t.keyGroupSymbols),
            ],
          ),
          widget.fills
              ? Expanded(child: grid)
              : SizedBox(height: (MediaQuery.sizeOf(context).height * 0.42).clamp(96.0, 232.0), child: grid),
        ],
      ),
    );
  }

  Widget _grid(List<List<String>> rows) => Directionality(
    textDirection: TextDirection.ltr,
    child: ListenableBuilder(
      listenable: widget.modifiers,
      builder: (context, _) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(4, 6, 4, 6),
        child: Column(
          children: [
            for (final row in rows)
              Row(
                children: [
                  for (var i = 0; i < rows.first.length; i++)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.all(2),
                        child: i < row.length ? _key(BarKey.parse(row[i])!) : const SizedBox.shrink(),
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
    ),
  );

  Widget _key(BarKey key) => KeyButton(
    value: key,
    keyPrefix: 'pad',
    compact: true,
    latch: _latchOf(key, widget.modifiers),
    arrowSlide: widget.arrowSlide,
    onTap: () => widget.onKey(key),
  );
}
