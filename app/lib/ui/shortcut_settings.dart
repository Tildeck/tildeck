import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show KeyDownEvent, KeyEvent, LogicalKeyboardKey;

import '../l10n/app_localizations.dart';
import '../local/local_shell.dart' show localTerminalsSupported;
import '../settings/shortcuts.dart';
import '../ssh/serial.dart' show serialSupported;
import '../theme.dart';
import 'app_commands.dart';
import 'desktop_sidebar.dart' show isDesktopLayout;
import 'form_section.dart';

class ShortcutSettings extends StatelessWidget {
  const ShortcutSettings({super.key, required this.shortcuts, required this.onChanged});

  final AppShortcuts shortcuts;
  final ValueChanged<AppShortcuts> onChanged;

  static bool _worksHere(BuildContext context, AppCommand command) => switch (command) {
    AppCommand.localTerminal => localTerminalsSupported,
    AppCommand.serialConnection => serialSupported,
    _ => !command.needsDesktopLayout || isDesktopLayout(context),
  };

  Future<void> _ask(BuildContext context, AppCommand command, {List<KeyChord>? offered}) async {
    final chosen = await showDialog<List<KeyChord>>(
      context: context,
      builder: (_) => _KeysDialog(command: command, shortcuts: shortcuts, offered: offered),
    );
    if (chosen != null) onChanged(shortcuts.change(command, chosen));
  }

  void _restore(BuildContext context, AppCommand command) =>
      shortcuts.othersUsing(command.usual, besides: command).isEmpty
      ? onChanged(shortcuts.change(command, command.usual))
      : _ask(context, command, offered: command.usual);

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final byPhone = !isDesktopLayout(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 6, bottom: 14),
          child: Text(
            byPhone ? t.shortcutsHelpPhone : t.shortcutsHelp,
            style: TextStyle(color: c.muted, fontSize: 13, height: 1.4),
          ),
        ),
        if (shortcuts.changed)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              key: const ValueKey('restoreShortcuts'),
              icon: const Icon(Icons.restart_alt_rounded),
              label: Text(t.shortcutsRestoreAll),
              onPressed: () => onChanged(const AppShortcuts()),
            ),
          ),
        for (final group in CommandGroup.values) ...[
          FormSectionTitle(switch (group) {
            CommandGroup.general => t.settingsGeneral,
            CommandGroup.tabs => t.shortcutsTabs,
            CommandGroup.split => t.shortcutsSplit,
            CommandGroup.terminal => t.settingsTerminal,
          }),
          for (final command in AppCommand.values)
            if (command.group == group && _worksHere(context, command))
              _CommandRow(
                command: command,
                keys: [for (final chord in shortcuts.of(command)) command.labelOf(chord)],
                onTap: () => _ask(context, command),
                onRestore: shortcuts.isUsual(command) ? null : () => _restore(context, command),
              ),
        ],
        FormSectionTitle(t.shortcutsFixed),
        for (final (keys, what) in [
          (['\u2192'], t.shortcutSuggestion),
          (['Shift+\u2191', 'Shift+\u2193'], t.shortcutMarkSuggestion),
          ([t.ctrlClick], t.openLink),
        ])
          _Row(label: what, keys: keys),
      ],
    );
  }
}

class _CommandRow extends StatelessWidget {
  const _CommandRow({required this.command, required this.keys, required this.onTap, required this.onRestore});

  final AppCommand command;
  final List<String> keys;
  final VoidCallback onTap;
  final VoidCallback? onRestore;

  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    child: InkWell(
      key: ValueKey('shortcut-${command.name}'),
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: _Row(
        label: commandLabel(AppLocalizations.of(context), command),
        keys: keys,
        end: onRestore == null
            ? null
            : IconButton(
                key: ValueKey('restoreShortcut-${command.name}'),
                tooltip: AppLocalizations.of(context).shortcutRestore,
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.restart_alt_rounded, size: 20, color: context.colors.brand),
                onPressed: onRestore,
              ),
      ),
    ),
  );
}

class _Row extends StatelessWidget {
  const _Row({required this.label, required this.keys, this.end});

  final String label;
  final List<String> keys;
  final Widget? end;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 44),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(
        children: [
          Expanded(child: Text(label)),
          const SizedBox(width: 12),
          Expanded(
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: 6,
              runSpacing: 6,
              children: [
                if (keys.isEmpty)
                  Text(
                    AppLocalizations.of(context).shortcutNone,
                    style: TextStyle(color: context.colors.muted, fontSize: 13),
                  ),
                for (final label in keys) KeyLabel(label),
              ],
            ),
          ),
          if (end != null) Padding(padding: const EdgeInsetsDirectional.only(start: 4), child: end),
        ],
      ),
    ),
  );
}

class _KeysDialog extends StatefulWidget {
  const _KeysDialog({required this.command, required this.shortcuts, this.offered});

  final AppCommand command;
  final AppShortcuts shortcuts;
  final List<KeyChord>? offered;

  @override
  State<_KeysDialog> createState() => _KeysDialogState();
}

class _KeysDialogState extends State<_KeysDialog> {
  late final _before = widget.shortcuts.of(widget.command);
  late List<KeyChord> _chords = widget.offered ?? _before;
  bool _refused = false;

  bool get _changed => !listEquals(_chords, _before);

  void _use() => Navigator.pop(context, _chords);

  KeyEventResult _onKey(FocusNode dialog, KeyEvent event) {
    if (event is! KeyDownEvent || KeyChord.isModifier(event)) return KeyEventResult.ignored;
    final pressed = KeyChord.pressed(event);
    final chord = pressed == null ? null : widget.command.accepts(pressed);
    if (chord == null && KeyChord.movesThroughForm(event)) {
      if (event.logicalKey != LogicalKeyboardKey.enter || !dialog.hasPrimaryFocus || !_changed) {
        return KeyEventResult.ignored;
      }
      _use();
      return KeyEventResult.handled;
    }
    setState(() {
      _refused = chord == null;
      if (chord != null) _chords = [chord];
    });
    return KeyEventResult.handled;
  }

  void _remove() => setState(() {
    _refused = false;
    _chords = const [];
  });

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final keys = [for (final chord in _chords) widget.command.labelOf(chord)];
    final others = widget.shortcuts.othersUsing(_chords, besides: widget.command);
    final takenFromPrograms = _changed && _chords.any((chord) => chord.isUsedByPrograms);
    Widget note(String text, {Color? color, Key? key}) => Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Text(
        text,
        key: key,
        textAlign: TextAlign.center,
        style: TextStyle(color: color ?? c.muted, height: 1.4),
      ),
    );
    return Focus(
      autofocus: true,
      onKeyEvent: _onKey,
      child: AlertDialog(
        title: Text(commandLabel(t, widget.command)),
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.command == AppCommand.goToTab ? t.shortcutPressDigit : t.shortcutPress,
                style: TextStyle(color: c.muted, height: 1.4),
              ),
              const SizedBox(height: 14),
              Container(
                constraints: const BoxConstraints(minHeight: 84),
                padding: const EdgeInsets.all(14),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: c.brand.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: others.isEmpty ? c.brand : c.danger),
                ),
                child: Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (keys.isEmpty) Text(t.shortcutNone, style: TextStyle(color: c.muted, fontSize: 15)),
                    for (final label in keys) KeyLabel(label, large: true),
                  ],
                ),
              ),
              if (_refused) note(t.shortcutRefused, color: c.danger, key: const ValueKey('shortcutRefused')),
              if (others.isNotEmpty)
                note(
                  t.shortcutConflict([for (final other in others) commandLabel(t, other)].join(', ')),
                  color: c.danger,
                  key: const ValueKey('shortcutConflict'),
                )
              else if (takenFromPrograms)
                note(t.shortcutFromPrograms, key: const ValueKey('shortcutFromPrograms')),
            ],
          ),
        ),
        actions: [
          if (_chords.isNotEmpty && others.isEmpty)
            TextButton(key: const ValueKey('removeShortcut'), onPressed: _remove, child: Text(t.shortcutRemove)),
          TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
          FilledButton(
            key: const ValueKey('useShortcut'),
            onPressed: _changed ? _use : null,
            child: Text(others.isEmpty ? t.done : t.shortcutTake),
          ),
        ],
      ),
    );
  }
}
