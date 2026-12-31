import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../local/local_shell.dart' show localTerminalsSupported;
import '../settings/device_settings.dart';
import '../ssh/ssh_connector.dart' show defaultTerminalType;
import '../terminal/keyword_highlighter.dart';
import '../terminal/session_logs.dart';
import '../terminal/terminal_options.dart';
import '../terminal/terminal_themes.dart';
import '../theme.dart';
import '../vault/command_store.dart';
import '../vault/models.dart';
import 'background_limits_row.dart';
import 'choice_field.dart';
import 'command_history.dart' show confirmClearCommands;
import 'font_choice.dart';
import 'host_editor_page.dart' show terminalTypes;
import 'key_bar_editor.dart';
import 'key_chooser.dart';
import 'local_shells.dart';
import 'logs_page.dart';
import 'settings_page.dart';
import 'terminal_appearance.dart';
import 'words_field.dart';

class TerminalLookSettings extends StatelessWidget {
  const TerminalLookSettings({super.key, required this.draft});

  final SettingsDraft draft;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final prefs = draft.prefs;
    final current = themeById(prefs.terminalTheme);
    final size = prefs.fontSize ?? defaultFontSize;
    final options = TerminalOptions.of(prefs);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 8),
        TerminalPreview(
          theme: current.theme,
          fontSize: size,
          fontFamily: options.fontFamily,
          lineHeight: options.lineHeight,
        ),
        SettingLabel(t.terminalFontLabel),
        FontDropdown(
          value: options.fontFamily,
          onChanged: (v) => draft.setPrefs(prefs.copyWith(fontFamily: v)),
        ),
        SettingLabel(t.fontSizeLabel, help: t.fontSizeHelp),
        Row(
          children: [
            Expanded(
              child: Slider(
                key: const ValueKey('fontSize'),
                value: size,
                min: minFontSize,
                max: maxFontSize,
                divisions: (maxFontSize - minFontSize).round(),
                label: '${size.round()}',
                onChanged: (v) => draft.setPrefs(prefs.copyWith(fontSize: v.roundToDouble())),
              ),
            ),
            SizedBox(
              width: 32,
              child: Text(
                '${size.round()}',
                key: const ValueKey('fontSizeValue'),
                textAlign: TextAlign.end,
                style: TextStyle(color: c.muted, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        SettingLabel(t.lineHeightLabel),
        Row(
          children: [
            Expanded(
              child: Slider(
                key: const ValueKey('lineHeight'),
                value: options.lineHeight,
                min: minLineHeight,
                max: maxLineHeight,
                divisions: 6,
                label: options.lineHeight.toStringAsFixed(1),
                onChanged: (v) => draft.setPrefs(prefs.copyWith(lineHeight: (v * 10).round() / 10)),
              ),
            ),
            SizedBox(
              width: 32,
              child: Text(
                options.lineHeight.toStringAsFixed(1),
                textAlign: TextAlign.end,
                style: TextStyle(color: c.muted, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        SettingLabel(t.cursorStyleLabel),
        SegmentedButton<String>(
          key: const ValueKey('cursorStyle'),
          showSelectedIcon: false,
          segments: [
            ButtonSegment(value: 'block', label: Text(t.cursorBlock)),
            ButtonSegment(value: 'underline', label: Text(t.cursorUnderline)),
            ButtonSegment(value: 'bar', label: Text(t.cursorBar)),
          ],
          selected: {prefs.cursorStyle ?? 'block'},
          onSelectionChanged: (v) => draft.setPrefs(prefs.copyWith(cursorStyle: v.single)),
        ),
        SettingLabel(t.terminalThemeLabel, help: t.syncedToAllDevices),
        PairedCards(
          width: 156,
          children: (width) => [
            for (final theme in terminalThemes)
              ThemeChip(
                theme: theme,
                width: width,
                selected: theme.id == current.id,
                onTap: () => draft.setPrefs(prefs.copyWith(terminalTheme: theme.id)),
              ),
          ],
        ),
        const SizedBox(height: 8),
        SwitchListTile(
          key: const ValueKey('highlightSwitch'),
          contentPadding: EdgeInsets.zero,
          value: prefs.highlight ?? true,
          onChanged: (v) => draft.setPrefs(prefs.copyWith(highlight: v)),
          title: Text(t.highlightLabel, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(t.highlightHelp, style: TextStyle(color: c.muted, fontSize: 13)),
        ),
        if (prefs.highlight ?? true)
          for (final (key, label, color, words, set) in [
            (
              'highlightErrors',
              t.highlightErrors,
              KeywordRules.errorColor,
              prefs.highlightErrors ?? KeywordRules.defaultErrors,
              (List<String> v) => prefs.copyWith(highlightErrors: v),
            ),
            (
              'highlightWarnings',
              t.highlightWarnings,
              KeywordRules.warningColor,
              prefs.highlightWarnings ?? KeywordRules.defaultWarnings,
              (List<String> v) => prefs.copyWith(highlightWarnings: v),
            ),
            (
              'highlightSuccess',
              t.highlightSuccess,
              KeywordRules.successColor,
              prefs.highlightSuccess ?? KeywordRules.defaultSuccess,
              (List<String> v) => prefs.copyWith(highlightSuccess: v),
            ),
          ])
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: WordsField(
                key: ValueKey(key),
                words: words,
                decoration: InputDecoration(
                  labelText: label,
                  isDense: true,
                  prefixIcon: Icon(Icons.circle, size: 14, color: color),
                ),
                onChanged: (words) => draft.setPrefs(set(words)),
              ),
            ),
        SettingLabel(t.bellLabel, help: t.bellHelp),
        SegmentedButton<BellMode>(
          key: const ValueKey('bellMode'),
          showSelectedIcon: false,
          segments: [
            ButtonSegment(value: BellMode.visual, label: Text(t.bellVisual)),
            ButtonSegment(value: BellMode.sound, label: Text(t.bellSound)),
            ButtonSegment(value: BellMode.none, label: Text(t.bellNone)),
          ],
          selected: {options.bell},
          onSelectionChanged: (v) => draft.setPrefs(prefs.copyWith(bell: v.single.name)),
        ),
        SettingLabel(t.scrollbackLabel, help: t.scrollbackHelp),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final lines in scrollbackChoices)
              ChoiceChip(
                key: ValueKey('scrollback-$lines'),
                label: Text(t.linesCount(lines)),
                selected: options.scrollback == lines,
                onSelected: (_) => draft.setPrefs(prefs.copyWith(scrollback: lines)),
              ),
          ],
        ),
      ],
    );
  }
}

class TypingSettings extends StatelessWidget {
  const TypingSettings({super.key, required this.draft, required this.touch});

  final SettingsDraft draft;
  final bool touch;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final prefs = draft.prefs;
    final options = TerminalOptions.of(prefs);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          key: const ValueKey('copyOnSelect'),
          contentPadding: EdgeInsets.zero,
          value: options.copyOnSelect,
          onChanged: (v) => draft.setPrefs(prefs.copyWith(copyOnSelect: v)),
          title: Text(t.copyOnSelectLabel, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(t.copyOnSelectHelp, style: TextStyle(color: c.muted, fontSize: 13)),
        ),
        if (!touch)
          SwitchListTile(
            key: const ValueKey('rightClickPaste'),
            contentPadding: EdgeInsets.zero,
            value: options.rightClickPaste,
            onChanged: (v) => draft.setPrefs(prefs.copyWith(rightClickPaste: v)),
            title: Text(t.rightClickPasteLabel, style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(t.rightClickPasteHelp, style: TextStyle(color: c.muted, fontSize: 13)),
          ),
        SwitchListTile(
          key: const ValueKey('confirmPaste'),
          contentPadding: EdgeInsets.zero,
          value: options.confirmMultilinePaste,
          onChanged: (v) => draft.setPrefs(prefs.copyWith(confirmMultilinePaste: v)),
          title: Text(t.confirmPasteLabel, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(t.confirmPasteHelp, style: TextStyle(color: c.muted, fontSize: 13)),
        ),
        SwitchListTile(
          key: const ValueKey('programClipboard'),
          contentPadding: EdgeInsets.zero,
          value: options.programClipboard,
          onChanged: (v) => draft.setPrefs(prefs.copyWith(programClipboard: v)),
          title: Text(t.programClipboardLabel, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(t.programClipboardHelp, style: TextStyle(color: c.muted, fontSize: 13)),
        ),
        SwitchListTile(
          key: const ValueKey('autocompleteSwitch'),
          contentPadding: EdgeInsets.zero,
          value: prefs.autocomplete ?? true,
          onChanged: (v) => draft.setPrefs(prefs.copyWith(autocomplete: v)),
          title: Text(t.autocompleteLabel, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(t.autocompleteHelp, style: TextStyle(color: c.muted, fontSize: 13)),
        ),
        SwitchListTile(
          key: const ValueKey('inputLineSwitch'),
          contentPadding: EdgeInsets.zero,
          value: options.inputLine,
          onChanged: (v) => draft.setPrefs(prefs.copyWith(inputLine: v)),
          title: Text(t.inputLineLabel, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(t.inputLineHelp, style: TextStyle(color: c.muted, fontSize: 13)),
        ),
        if (touch) ...[
          SettingLabel(t.gesturesLabel),
          SwitchListTile(
            key: const ValueKey('gestureArrows'),
            contentPadding: EdgeInsets.zero,
            value: options.gestureArrows,
            onChanged: (v) => draft.setPrefs(prefs.copyWith(gestureArrows: v)),
            title: Text(t.gestureArrowsLabel, style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(t.gestureArrowsHelp, style: TextStyle(color: c.muted, fontSize: 13)),
          ),
          SwitchListTile(
            key: const ValueKey('gestureDoubleTapTab'),
            contentPadding: EdgeInsets.zero,
            value: options.gestureDoubleTapTab,
            onChanged: (v) => draft.setPrefs(prefs.copyWith(gestureDoubleTapTab: v)),
            title: Text(t.gestureTabLabel, style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(t.gestureTabHelp, style: TextStyle(color: c.muted, fontSize: 13)),
          ),
          SwitchListTile(
            key: const ValueKey('gestureTwoFingers'),
            contentPadding: EdgeInsets.zero,
            value: options.gestureTwoFingers,
            onChanged: (v) => draft.setPrefs(prefs.copyWith(gestureTwoFingers: v)),
            title: Text(t.gesturePagesLabel, style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(t.gesturePagesHelp, style: TextStyle(color: c.muted, fontSize: 13)),
          ),
          SwitchListTile(
            key: const ValueKey('gestureThreeFingers'),
            contentPadding: EdgeInsets.zero,
            value: options.gestureThreeFingers,
            onChanged: (v) => draft.setPrefs(prefs.copyWith(gestureThreeFingers: v)),
            title: Text(t.gestureThreeFingersLabel, style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(t.gestureThreeFingersHelp, style: TextStyle(color: c.muted, fontSize: 13)),
          ),
          SettingLabel(t.arrowSpeedLabel, help: t.arrowSpeedHelp),
          SegmentedButton<ArrowSpeed>(
            key: const ValueKey('arrowSpeed'),
            showSelectedIcon: false,
            segments: [
              ButtonSegment(value: ArrowSpeed.slow, label: Text(t.arrowSpeedSlow)),
              ButtonSegment(value: ArrowSpeed.normal, label: Text(t.arrowSpeedNormal)),
              ButtonSegment(value: ArrowSpeed.fast, label: Text(t.arrowSpeedFast)),
            ],
            selected: {options.arrowSpeed},
            onSelectionChanged: (v) => draft.setPrefs(prefs.copyWith(arrowSpeed: v.single.name)),
          ),
          SettingLabel(t.volumeKeysLabel, help: t.volumeKeysHelp),
          const SizedBox(height: 8),
          for (final (name, label, chosen, off, save) in [
            (
              'volumeUpKey',
              t.volumeUpLabel,
              options.volumeUp,
              t.volumeKeyOff,
              (String id) => draft.prefs.copyWith(volumeUpKey: id),
            ),
            (
              'volumeDownKey',
              t.volumeDownLabel,
              options.volumeDown,
              t.volumeKeyOff,
              (String id) => draft.prefs.copyWith(volumeDownKey: id),
            ),
            ('shakeKey', t.shakeLabel, options.shake, t.shakeOff, (String id) => draft.prefs.copyWith(shakeKey: id)),
          ]) ...[
            KeyChoiceField(
              key: ValueKey(name),
              label: label,
              value: chosen,
              offLabel: off,
              onChanged: (id) => draft.setPrefs(save(id)),
            ),
            const SizedBox(height: 14),
          ],
          ListTile(
            key: const ValueKey('editKeyBar'),
            contentPadding: EdgeInsets.zero,
            title: Text(t.keyBarTitle, style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(t.keyBarHelp, style: TextStyle(color: c.muted, fontSize: 13)),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () =>
                Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => KeyBarEditorPage(draft: draft))),
          ),
        ],
      ],
    );
  }
}

class ConnectionSettings extends StatelessWidget {
  const ConnectionSettings({super.key, required this.draft});

  final SettingsDraft draft;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final prefs = draft.prefs;
    final options = TerminalOptions.of(prefs);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          key: const ValueKey('autoReconnect'),
          contentPadding: EdgeInsets.zero,
          value: options.autoReconnect,
          onChanged: (v) => draft.setPrefs(prefs.copyWith(autoReconnect: v)),
          title: Text(t.autoReconnectLabel, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(t.autoReconnectHelp, style: TextStyle(color: c.muted, fontSize: 13)),
        ),
        const BackgroundLimitsRow(),
        SettingLabel(t.keepAliveLabel, help: t.keepAliveHelp),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final seconds in PreferencesEntry.keepAliveChoices)
              ChoiceChip(
                key: ValueKey('keepAlive-$seconds'),
                label: Text(
                  seconds == 0
                      ? t.keepAliveOff
                      : seconds < 60
                      ? t.keepAliveSeconds(seconds)
                      : t.minutesCount(seconds ~/ 60),
                ),
                selected: (prefs.keepAliveSeconds ?? PreferencesEntry.defaultKeepAliveSeconds) == seconds,
                onSelected: (_) => draft.setPrefs(prefs.copyWith(keepAliveSeconds: seconds)),
              ),
          ],
        ),
        const SizedBox(height: 8),
        SwitchListTile(
          key: const ValueKey('postQuantumSwitch'),
          contentPadding: EdgeInsets.zero,
          value: prefs.postQuantum ?? true,
          onChanged: (v) => draft.setPrefs(prefs.copyWith(postQuantum: v)),
          title: Text(t.postQuantumLabel, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(t.postQuantumHelp, style: TextStyle(color: c.muted, fontSize: 13)),
        ),
        SwitchListTile(
          key: const ValueKey('confirmCloseSwitch'),
          contentPadding: EdgeInsets.zero,
          value: draft.device.confirmClose,
          onChanged: (v) => draft.setDevice(draft.device.copyWith(confirmClose: v)),
          title: Text(t.confirmCloseLabel, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(t.confirmCloseHelp, style: TextStyle(color: c.muted, fontSize: 13)),
        ),
        SwitchListTile(
          key: const ValueKey('detectSystemSwitch'),
          contentPadding: EdgeInsets.zero,
          value: prefs.detectSystem ?? true,
          onChanged: (v) => draft.setPrefs(prefs.copyWith(detectSystem: v)),
          title: Text(t.detectSystemLabel, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(t.detectSystemHelp, style: TextStyle(color: c.muted, fontSize: 13)),
        ),
        SwitchListTile(
          key: const ValueKey('serverUsageSwitch'),
          contentPadding: EdgeInsets.zero,
          value: prefs.serverUsage ?? true,
          onChanged: (v) => draft.setPrefs(prefs.copyWith(serverUsage: v)),
          title: Text(t.serverUsageLabel, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(t.serverUsageHelp, style: TextStyle(color: c.muted, fontSize: 13)),
        ),
        const SizedBox(height: 8),
        ChoiceField(
          fieldKey: const ValueKey('defaultTerminalType'),
          label: t.terminalTypeLabel,
          help: t.terminalTypeHelp,
          value: ChoiceField.idOf(prefs.terminalType),
          options: {
            for (final type in {...terminalTypes, ?ChoiceField.idOf(prefs.terminalType)})
              if (type != defaultTerminalType) type: type,
          },
          emptyLabel: defaultTerminalType,
          onChanged: (type) => draft.setPrefs(prefs.copyWith(terminalType: type ?? '')),
        ),
        if (localTerminalsSupported) ...[
          SettingLabel(t.defaultLocalTerminal, help: t.thisDeviceOnly),
          LocalShellSettings(device: draft.device, onChanged: draft.setDevice),
          const SizedBox(height: 8),
        ],
      ],
    );
  }
}

class LogSettings extends StatelessWidget {
  const LogSettings({super.key, required this.draft, required this.commands, required this.logs});

  final SettingsDraft draft;
  final CommandStore? commands;
  final SessionLogs? logs;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final prefs = draft.prefs;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          key: const ValueKey('sessionLogs'),
          contentPadding: EdgeInsets.zero,
          value: draft.device.sessionLogs,
          onChanged: (v) => draft.setDevice(draft.device.copyWith(sessionLogs: v)),
          title: Text(t.sessionLogsLabel, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(t.sessionLogsHelp, style: TextStyle(color: c.muted, fontSize: 13)),
        ),
        const SizedBox(height: 6),
        ChoiceField(
          fieldKey: const ValueKey('sessionLogDays'),
          label: t.logKeepLabel,
          value: draft.device.sessionLogDays?.toString(),
          options: {for (final days in DeviceSettings.sessionLogDayChoices) '$days': t.logKeepDays(days)},
          emptyLabel: t.logKeepForever,
          help: t.logKeepHelp,
          onChanged: (days) =>
              draft.setDevice(draft.device.copyWith(sessionLogDays: () => days == null ? null : int.parse(days))),
        ),
        if (logs case final logs?)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              key: const ValueKey('openSessionLogs'),
              icon: const Icon(Icons.article_outlined),
              label: Text(t.openSessionLogs),
              onPressed: () => openLogs(context, logs: logs, vault: draft.vault, settings: draft.store),
            ),
          ),
        const SizedBox(height: 8),
        SwitchListTile(
          key: const ValueKey('serverHistorySwitch'),
          contentPadding: EdgeInsets.zero,
          value: prefs.readsServerHistory,
          onChanged: (v) => draft.setPrefs(prefs.copyWith(serverHistory: v)),
          title: Text(t.serverHistoryLabel, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(t.serverHistoryHelp, style: TextStyle(color: c.muted, fontSize: 13)),
        ),
        SwitchListTile(
          key: const ValueKey('saveCommandsSwitch'),
          contentPadding: EdgeInsets.zero,
          value: prefs.saveCommands ?? true,
          onChanged: (v) => draft.setPrefs(prefs.copyWith(saveCommands: v)),
          title: Text(t.saveCommandsLabel, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(t.saveCommandsHelp, style: TextStyle(color: c.muted, fontSize: 13)),
        ),
        if (draft.vault.commandHistories.isNotEmpty)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              key: const ValueKey('clearCommands'),
              icon: const Icon(Icons.delete_sweep_outlined),
              label: Text(t.clearCommands),
              onPressed: () => confirmClearCommands(context, draft.vault, store: commands),
            ),
          ),
      ],
    );
  }
}
