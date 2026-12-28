import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:xterm/xterm.dart';

import '../l10n/app_localizations.dart';
import '../local/local_shell.dart' show localTerminalsSupported;
import '../settings/device_settings.dart';
import '../ssh/ssh_connector.dart' show defaultTerminalType;
import '../terminal/keyword_highlighter.dart';
import '../terminal/session_logs.dart';
import '../terminal/terminal_options.dart';
import '../terminal/terminal_themes.dart';
import '../theme.dart';
import '../updates.dart';
import '../vault/biometric_unlock.dart';
import '../vault/command_store.dart';
import '../vault/models.dart';
import '../vault/take_back.dart';
import '../vault/vault.dart';
import 'about_settings.dart';
import 'account_page.dart';
import 'background_limits_row.dart';
import 'backup_page.dart';
import 'biometric_settings.dart';
import 'choice_card.dart';
import 'choice_field.dart';
import 'command_history.dart' show confirmClearCommands;
import 'desktop_sidebar.dart';
import 'erase_vault_page.dart';
import 'file_settings.dart';
import 'host_editor_page.dart' show terminalTypes;
import 'key_bar_editor.dart';
import 'font_choice.dart';
import 'key_chooser.dart';
import 'local_shells.dart';
import 'logs_page.dart';
import 'password_pages.dart';
import 'shortcut_settings.dart';
import 'teams_page.dart';
import 'terminal_appearance.dart';
import 'two_factor.dart';
import 'update_dialog.dart';
import 'words_field.dart';

enum SettingsCategory { general, terminal, files, security, password, account, team, backup, shortcuts, about }

String settingsTitle(AppLocalizations t, SettingsCategory category) => switch (category) {
  SettingsCategory.general => t.settingsGeneral,
  SettingsCategory.terminal => t.settingsTerminal,
  SettingsCategory.files => t.filesTitle,
  SettingsCategory.security => t.settingsSecurity,
  SettingsCategory.password => t.navMasterPassword,
  SettingsCategory.account => t.settingsAccount,
  SettingsCategory.team => t.teamTitle,
  SettingsCategory.backup => t.settingsBackup,
  SettingsCategory.shortcuts => t.keyboardShortcuts,
  SettingsCategory.about => t.settingsAbout,
};

IconData settingsIcon(SettingsCategory category) => switch (category) {
  SettingsCategory.general => Icons.tune_rounded,
  SettingsCategory.terminal => Icons.terminal_rounded,
  SettingsCategory.files => Icons.folder_outlined,
  SettingsCategory.security => Icons.shield_outlined,
  SettingsCategory.password => Icons.password_rounded,
  SettingsCategory.account => Icons.cloud_sync_outlined,
  SettingsCategory.team => Icons.groups_outlined,
  SettingsCategory.backup => Icons.save_alt_rounded,
  SettingsCategory.shortcuts => Icons.keyboard_outlined,
  SettingsCategory.about => Icons.info_outline_rounded,
};

/// Everything that can be set, in one place: on the desktop the groups
/// beside their content, on a phone a list of groups that open as pages.
///
/// The settings of the general, terminal, and security groups are edited
/// together and saved with one bar. The master password and the account
/// are actions, with their own buttons.
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.vault,
    required this.settings,
    required this.sync,
    this.initial = SettingsCategory.general,
    this.mobileOptions,
    this.neverLockOption,
    this.biometrics,
    this.commands,
    this.logs,
    this.closing,
  });

  final PersonalVault vault;
  final CommandStore? commands;
  final SessionLogs? logs;
  final AppClosing? closing;
  final DeviceSettingsStore settings;
  final SyncServices sync;
  final SettingsCategory initial;

  /// Biometric unlock on this device; null hides it.
  final BiometricUnlock? biometrics;

  /// The options only a phone has: locking in the background and blocking
  /// screenshots. Null shows them on Android only.
  final bool? mobileOptions;

  final bool? neverLockOption;

  @override
  State<SettingsPage> createState() => SettingsPageState();
}

class SettingsPageState extends State<SettingsPage> {
  late final _draft = SettingsDraft(widget.vault, widget.settings);
  late SettingsCategory _category = widget.initial;

  bool get hasUnsavedChanges => _draft.dirty;

  bool get _mobileOptions => widget.mobileOptions ?? Platform.isAndroid;

  @override
  void dispose() {
    _draft.dispose();
    super.dispose();
  }

  void open(SettingsCategory category) => isDesktopLayout(context) ? _choose(category) : _push(category);

  void _choose(SettingsCategory category) => setState(() => _category = category);

  void _push(SettingsCategory category) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => _content(category)));

  Iterable<SettingsCategory> get _shownCategories =>
      SettingsCategory.values.where((category) => category != SettingsCategory.team || widget.sync.teams != null);

  Color? _mark(BuildContext context, SettingsCategory category) => switch (category) {
    SettingsCategory.account when widget.sync.engine.problem != null => context.colors.danger,
    SettingsCategory.account
        when widget.sync.engine.details?.twoFactorDue != null ||
            (widget.sync.engine.details?.hasWaitingDevice ?? false) =>
      context.colors.brand,
    SettingsCategory.about when UpdateScope.of(context)?.state == UpdateState.available => context.colors.brand,
    _ => null,
  };

  Widget _leading(BuildContext context, SettingsCategory category, Widget icon) {
    final mark = _mark(context, category);
    return Badge(
      key: ValueKey('mark-${category.name}'),
      isLabelVisible: mark != null,
      backgroundColor: mark,
      child: icon,
    );
  }

  Widget _content(SettingsCategory c) => switch (c) {
    SettingsCategory.general => _SettingsForm(
      title: settingsTitle(AppLocalizations.of(context), c),
      draft: _draft,
      content: () => _GeneralSettings(draft: _draft),
    ),
    SettingsCategory.terminal => _SettingsForm(
      title: settingsTitle(AppLocalizations.of(context), c),
      draft: _draft,
      content: () =>
          _TerminalSettings(draft: _draft, commands: widget.commands, logs: widget.logs, touch: _mobileOptions),
    ),
    SettingsCategory.files => _SettingsForm(
      title: settingsTitle(AppLocalizations.of(context), c),
      draft: _draft,
      content: () => FileSettings(device: _draft.device, onChanged: _draft.setDevice),
    ),
    SettingsCategory.security => _SettingsForm(
      title: settingsTitle(AppLocalizations.of(context), c),
      draft: _draft,
      content: () => _SecuritySettings(
        draft: _draft,
        mobileOptions: _mobileOptions,
        neverLockOption: widget.neverLockOption ?? Platform.isWindows,
        sync: widget.sync,
        biometrics: widget.biometrics,
      ),
    ),
    SettingsCategory.about => _SettingsForm(
      title: settingsTitle(AppLocalizations.of(context), c),
      draft: _draft,
      content: () => AboutSettings(draft: _draft, closing: widget.closing),
    ),
    SettingsCategory.password => ChangePasswordPage(services: widget.sync),
    SettingsCategory.account => AccountPage(services: widget.sync),
    SettingsCategory.team => switch (widget.sync.teams) {
      final teams? => TeamsPage(teams: teams, onAccount: () => open(SettingsCategory.account)),
      null => const SizedBox.shrink(),
    },
    SettingsCategory.backup => Scaffold(
      appBar: AppBar(title: Text(settingsTitle(AppLocalizations.of(context), c))),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: EdgeInsets.fromLTRB(24, 8, 24, 32 + MediaQuery.paddingOf(context).bottom),
            children: [BackupPanel(vault: widget.vault)],
          ),
        ),
      ),
    ),
    SettingsCategory.shortcuts => _SettingsForm(
      title: settingsTitle(AppLocalizations.of(context), c),
      draft: _draft,
      content: () => ShortcutSettings(
        shortcuts: _draft.device.shortcuts,
        onChanged: (shortcuts) => _draft.setDevice(_draft.device.copyWith(shortcuts: shortcuts)),
      ),
    ),
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.sync.engine,
    builder: (context, _) => isDesktopLayout(context) ? _desktop(context) : _mobile(context),
  );

  static const _roomForNames = 680.0;

  Widget _desktop(BuildContext context) => Scaffold(
    body: LayoutBuilder(
      builder: (context, box) => Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _categories(context, named: box.maxWidth >= _roomForNames),
          Expanded(
            child: KeyedSubtree(key: ValueKey(_category), child: deskSectionTheme(context, _content(_category))),
          ),
        ],
      ),
    ),
  );

  Widget _categories(BuildContext context, {required bool named}) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(10));
    final chosen = c.brand.withValues(alpha: 0.14);
    return Container(
      width: named ? 240 : 56,
      decoration: BoxDecoration(
        border: BorderDirectional(end: BorderSide(color: c.line)),
      ),
      child: Material(
        color: c.surface,
        child: ListView(
          padding: named ? const EdgeInsets.fromLTRB(12, 24, 12, 12) : const EdgeInsets.fromLTRB(8, 16, 7, 12),
          children: [
            if (named)
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(14, 4, 8, 16),
                child: Text(
                  t.settingsTitle,
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800),
                ),
              ),
            for (final category in _shownCategories)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 1),
                child: named
                    ? ListTile(
                        key: ValueKey('settings-${category.name}'),
                        selected: category == _category,
                        selectedColor: c.ink,
                        selectedTileColor: chosen,
                        shape: shape,
                        leading: _leading(context, category, Icon(settingsIcon(category), size: 20)),
                        title: Text(settingsTitle(t, category), style: const TextStyle(fontWeight: FontWeight.w600)),
                        onTap: () => _choose(category),
                      )
                    : IconButton(
                        key: ValueKey('settings-${category.name}'),
                        tooltip: settingsTitle(t, category),
                        isSelected: category == _category,
                        style: IconButton.styleFrom(
                          backgroundColor: category == _category ? chosen : null,
                          foregroundColor: category == _category ? c.ink : c.muted,
                          minimumSize: const Size(40, 40),
                          shape: shape,
                        ),
                        icon: _leading(context, category, Icon(settingsIcon(category), size: 20)),
                        onPressed: () => _choose(category),
                      ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _mobile(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return Scaffold(
      appBar: AppBar(title: Text(t.settingsTitle)),
      bottomNavigationBar: SaveBar(draft: _draft),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          for (final category in _shownCategories)
            ListTile(
              key: ValueKey('settings-${category.name}'),
              leading: _leading(context, category, Icon(settingsIcon(category), color: c.brand)),
              title: Text(settingsTitle(t, category), style: const TextStyle(fontWeight: FontWeight.w600)),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => _push(category),
            ),
        ],
      ),
    );
  }
}

class SettingsDraft extends ChangeNotifier {
  SettingsDraft(this.vault, this.store)
    : device = store.value,
      prefs = vault.preferences,
      _deviceBefore = store.value,
      _prefsBefore = vault.preferences {
    vault.addListener(_stored);
    store.addListener(_stored);
  }

  final PersonalVault vault;
  final DeviceSettingsStore store;
  DeviceSettings device;
  PreferencesEntry prefs;

  DeviceSettings _deviceBefore;
  PreferencesEntry _prefsBefore;

  bool get dirty => device != _deviceBefore || !_samePrefs(prefs, _prefsBefore);

  static bool _samePrefs(PreferencesEntry a, PreferencesEntry b) =>
      jsonEncode(a.dataJson()) == jsonEncode(b.dataJson());

  void _stored() {
    if (!dirty) return reset();
    final latest = store.value;
    if (latest == _deviceBefore) return;
    final edited = device.editedOnto(latest, since: _deviceBefore);
    _deviceBefore = latest;
    setDevice(edited);
  }

  void setDevice(DeviceSettings value) {
    device = value;
    notifyListeners();
  }

  void setPrefs(PreferencesEntry value) {
    prefs = value;
    notifyListeners();
  }

  void neverAutoLock() {
    prefs = prefs.copyWith(autoLockMinutes: () => _prefsBefore.autoLockMinutes);
    setDevice(device.copyWith(neverAutoLock: true));
  }

  void reset() {
    device = _deviceBefore = store.value;
    prefs = _prefsBefore = vault.preferences;
    notifyListeners();
  }

  Future<void> save() async {
    if (_samePrefs(prefs, _prefsBefore)) {
      await _saveDevice();
    } else {
      await vault.putAllOrNone([onLatest(vault, prefs, opened: _prefsBefore)], togetherWith: _saveDevice);
    }
    reset();
  }

  Future<void> _saveDevice() => store.updateOnceWritten((now) {
    final programsKept = identical(device.openWith, _deviceBefore.openWith);
    return device.withStateOf(now).copyWith(openWith: programsKept ? now.openWith : null);
  });

  @override
  void dispose() {
    vault.removeListener(_stored);
    store.removeListener(_stored);
    super.dispose();
  }
}

class _SettingsForm extends StatelessWidget {
  const _SettingsForm({required this.title, required this.draft, required this.content});

  final String title;
  final SettingsDraft draft;
  final Widget Function() content;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: Column(
        children: [
          Expanded(
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: ListenableBuilder(
                  listenable: draft,
                  builder: (context, _) => ListView(
                    padding: EdgeInsets.fromLTRB(24, 8, 24, 32 + MediaQuery.paddingOf(context).bottom),
                    children: [content()],
                  ),
                ),
              ),
            ),
          ),
          SaveBar(draft: draft),
        ],
      ),
    );
  }
}

class SaveBar extends StatefulWidget {
  const SaveBar({super.key, required this.draft});

  final SettingsDraft draft;

  @override
  State<SaveBar> createState() => _SaveBarState();
}

class _SaveBarState extends State<SaveBar> {
  bool _busy = false;
  bool _notSaved = false;

  void _discard() {
    _notSaved = false;
    widget.draft.reset();
  }

  Future<void> _save() async {
    final messenger = ScaffoldMessenger.of(context);
    final draft = widget.draft;
    void makeRoom() {
      if (draft.dirty) messenger.hideCurrentSnackBar();
    }

    setState(() {
      _busy = true;
      _notSaved = false;
    });
    try {
      await draft.save();
      final message = messenger.showSnackBar(
        SnackBar(content: Builder(builder: (context) => Text(AppLocalizations.of(context).settingsSaved))),
      );
      draft.addListener(makeRoom);
      message.closed.whenComplete(() => draft.removeListener(makeRoom)).ignore();
    } on FileSystemException {
      if (mounted) setState(() => _notSaved = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return ListenableBuilder(
      listenable: widget.draft,
      builder: (context, _) {
        if (!widget.draft.dirty) return const SizedBox.shrink();
        return Container(
          key: const ValueKey('saveBar'),
          decoration: BoxDecoration(
            color: c.surface,
            border: Border(top: BorderSide(color: c.line)),
          ),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              child: Row(
                children: [
                  Icon(
                    _notSaved ? Icons.error_outline_rounded : Icons.edit_note_rounded,
                    color: _notSaved ? c.danger : c.brand,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _notSaved ? t.settingsNotSaved : t.unsavedChanges,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('discardSettings'),
                    onPressed: _busy ? null : _discard,
                    child: Text(t.cancel),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    key: const ValueKey('saveSettings'),
                    onPressed: _busy ? null : _save,
                    child: Text(t.save),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// A setting's label, with its explanation under it.
class _Label extends StatelessWidget {
  const _Label(this.title, [this.help]);

  final String title;
  final String? help;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(top: 22, bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: context.shape.text(15)),
          ),
          if (help != null) ...[const SizedBox(height: 3), Text(help!, style: TextStyle(color: c.muted, fontSize: 13))],
        ],
      ),
    );
  }
}

class _GeneralSettings extends StatelessWidget {
  const _GeneralSettings({required this.draft});

  final SettingsDraft draft;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final device = draft.device;
    String native(String code) => lookupAppLocalizations(Locale(code)).nativeLanguageName;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Label(t.settingsLanguage),
        SegmentedButton<String>(
          key: const ValueKey('languageChoice'),
          showSelectedIcon: false,
          segments: [
            ButtonSegment(value: '', label: Text(t.languageSystem)),
            ButtonSegment(value: 'he', label: Text(native('he'))),
            ButtonSegment(value: 'en', label: Text(native('en'))),
          ],
          selected: {device.locale?.languageCode ?? ''},
          onSelectionChanged: (v) =>
              draft.setDevice(device.copyWith(locale: () => v.single.isEmpty ? null : Locale(v.single))),
        ),
        _Label(t.settingsTheme),
        SegmentedButton<ThemeMode>(
          key: const ValueKey('themeChoice'),
          showSelectedIcon: false,
          segments: [
            ButtonSegment(value: ThemeMode.system, label: Text(t.themeSystem)),
            ButtonSegment(value: ThemeMode.light, label: Text(t.themeLight)),
            ButtonSegment(value: ThemeMode.dark, label: Text(t.themeDark)),
          ],
          selected: {device.themeMode},
          onSelectionChanged: (v) => draft.setDevice(device.copyWith(themeMode: v.single)),
        ),
        _Label(t.settingsLook),
        PairedCards(
          width: 176,
          children: (width) => [
            for (final (palette, name) in [
              (ThemePalette.tildeck, t.paletteTildeck),
              (ThemePalette.midnight, t.paletteMidnight),
              (ThemePalette.daylight, t.paletteDaylight),
            ])
              _PaletteChoice(
                palette: palette,
                width: width,
                name: name,
                selected: device.palette == palette,
                onTap: () => draft.setDevice(device.copyWith(palette: palette)),
              ),
          ],
        ),
        if (isDesktopLayout(context)) ...[
          _Label(t.settingsHostList),
          SwitchListTile(
            key: const ValueKey('connectOnDoubleClick'),
            contentPadding: EdgeInsets.zero,
            value: draft.prefs.connectOnDoubleClick ?? false,
            onChanged: (v) => draft.setPrefs(draft.prefs.copyWith(connectOnDoubleClick: v)),
            title: Text(t.connectOnDoubleClick, style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(t.connectOnDoubleClickHelp, style: TextStyle(color: context.colors.muted, fontSize: 13)),
          ),
        ],
      ],
    );
  }
}

class _PaletteChoice extends StatelessWidget {
  const _PaletteChoice({
    required this.palette,
    required this.name,
    required this.selected,
    required this.onTap,
    required this.width,
  });

  final ThemePalette palette;
  final double width;
  final String name;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    Widget sample(Brightness brightness) {
      final p = TildeckColors.of(palette, brightness);
      return Expanded(
        child: Container(
          color: p.page,
          child: Row(
            children: [
              Container(width: 18, color: p.desk),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        height: 8,
                        decoration: BoxDecoration(color: p.brand, borderRadius: BorderRadius.circular(3)),
                      ),
                      const SizedBox(height: 5),
                      Container(
                        height: 16,
                        decoration: BoxDecoration(
                          color: p.raised,
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: p.cardLine),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Container(
                        height: 16,
                        decoration: BoxDecoration(
                          color: p.raised,
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: p.cardLine),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Semantics(
      selected: selected,
      button: true,
      label: name,
      child: InkWell(
        key: ValueKey('palette-${palette.name}'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          width: width,
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: selected ? c.brand : c.line, width: selected ? 2 : 1),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  height: 72,
                  // The light side, then the dark: in that order in either direction.
                  child: Directionality(
                    textDirection: TextDirection.ltr,
                    child: Row(children: [sample(Brightness.light), sample(Brightness.dark)]),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 8, 4, 2),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(name, style: const TextStyle(fontWeight: FontWeight.w700)),
                    ),
                    if (selected) Icon(Icons.check_circle_rounded, size: 18, color: c.brand),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TerminalSettings extends StatelessWidget {
  const _TerminalSettings({required this.draft, required this.commands, required this.logs, required this.touch});

  final CommandStore? commands;
  final SessionLogs? logs;

  final SettingsDraft draft;
  final bool touch;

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
        _Label(t.terminalFontLabel),
        FontDropdown(
          value: options.fontFamily,
          onChanged: (v) => draft.setPrefs(prefs.copyWith(fontFamily: v)),
        ),
        _Label(t.fontSizeLabel, t.fontSizeHelp),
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
        _Label(t.lineHeightLabel),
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
        _Label(t.cursorStyleLabel),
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
        _Label(t.bellLabel, t.bellHelp),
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
        const SizedBox(height: 22),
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
        _Label(t.scrollbackLabel, t.scrollbackHelp),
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
        const SizedBox(height: 8),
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
        if (touch) ...[
          _Label(t.gesturesLabel),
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
          _Label(t.arrowSpeedLabel, t.arrowSpeedHelp),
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
          _Label(t.volumeKeysLabel, t.volumeKeysHelp),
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
        if (localTerminalsSupported) ...[
          _Label(t.defaultLocalTerminal, t.thisDeviceOnly),
          LocalShellSettings(device: draft.device, onChanged: draft.setDevice),
          const SizedBox(height: 8),
        ],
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
        SwitchListTile(
          key: const ValueKey('autoReconnect'),
          contentPadding: EdgeInsets.zero,
          value: options.autoReconnect,
          onChanged: (v) => draft.setPrefs(prefs.copyWith(autoReconnect: v)),
          title: Text(t.autoReconnectLabel, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(t.autoReconnectHelp, style: TextStyle(color: c.muted, fontSize: 13)),
        ),
        const BackgroundLimitsRow(),
        _Label(t.keepAliveLabel, t.keepAliveHelp),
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
        _Label(t.terminalThemeLabel, t.syncedToAllDevices),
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
      ],
    );
  }
}

class _SecuritySettings extends StatelessWidget {
  const _SecuritySettings({
    required this.draft,
    required this.mobileOptions,
    required this.neverLockOption,
    required this.sync,
    this.biometrics,
  });

  final SettingsDraft draft;
  final bool mobileOptions;
  final bool neverLockOption;
  final SyncServices sync;
  final BiometricUnlock? biometrics;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final prefs = draft.prefs;
    final device = draft.device;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (biometrics != null) ...[
          const SizedBox(height: 12),
          BiometricSettings(key: const ValueKey('biometric'), biometrics: biometrics!),
        ],
        _Label(t.autoLockLabel, neverLockOption ? t.autoLockHelpComputer : t.autoLockHelp),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final minutes in PreferencesEntry.autoLockChoices)
              ChoiceChip(
                key: ValueKey('autoLock-$minutes'),
                label: Text(minutes >= 60 ? t.hoursCount(minutes ~/ 60) : t.minutesCount(minutes)),
                selected:
                    !device.neverAutoLock &&
                    (prefs.autoLockMinutes ?? PreferencesEntry.defaultAutoLockMinutes) == minutes,
                onSelected: (_) => draft
                  ..setPrefs(prefs.copyWith(autoLockMinutes: () => minutes))
                  ..setDevice(device.copyWith(neverAutoLock: false)),
              ),
            if (neverLockOption)
              ChoiceChip(
                key: const ValueKey('autoLock-never'),
                label: Text(t.autoLockNever),
                selected: device.neverAutoLock,
                onSelected: (_) => draft.neverAutoLock(),
              ),
          ],
        ),
        if (mobileOptions) ...[
          _Label(t.backgroundLockLabel, t.thisDeviceOnly),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final choice in BackgroundLock.values)
                ChoiceChip(
                  key: ValueKey('backgroundLock-${choice.name}'),
                  label: Text(switch (choice) {
                    BackgroundLock.immediately => t.backgroundLockImmediately,
                    BackgroundLock.oneMinute => t.backgroundLockOneMinute,
                    BackgroundLock.fiveMinutes => t.backgroundLockFiveMinutes,
                    BackgroundLock.never => t.backgroundLockNever,
                  }),
                  selected: device.backgroundLock == choice,
                  onSelected: (_) => draft.setDevice(device.copyWith(backgroundLock: choice)),
                ),
            ],
          ),
          const SizedBox(height: 14),
          SwitchListTile(
            key: const ValueKey('blockScreenshots'),
            contentPadding: EdgeInsets.zero,
            value: device.blockScreenshots,
            onChanged: (v) => draft.setDevice(device.copyWith(blockScreenshots: v)),
            title: Text(t.blockScreenshotsLabel, style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(t.blockScreenshotsHelp, style: TextStyle(color: c.muted, fontSize: 13)),
          ),
        ],
        const SizedBox(height: 22),
        Divider(color: c.line),
        const SizedBox(height: 14),
        TwoFactorSettings(key: const ValueKey('twoFactor'), services: sync),
        const SizedBox(height: 22),
        Divider(color: c.line),
        const SizedBox(height: 14),
        ChoiceCard(
          key: const ValueKey('openErase'),
          icon: Icons.delete_forever_outlined,
          color: c.danger,
          title: t.eraseVaultTitle,
          help: t.eraseVaultHelp,
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => EraseVaultPage(vault: draft.vault, sync: sync, biometrics: biometrics),
            ),
          ),
        ),
      ],
    );
  }
}

/// A few lines of a shell in the chosen scheme and size.
class TerminalPreview extends StatelessWidget {
  const TerminalPreview({
    super.key,
    required this.theme,
    required this.fontSize,
    this.fontFamily = 'JetBrainsMono',
    this.lineHeight = 1.3,
  });

  final TerminalTheme theme;
  final double fontSize;
  final String fontFamily;
  final double lineHeight;

  @override
  Widget build(BuildContext context) {
    TextSpan span(String text, Color color, {bool bold = false}) => TextSpan(
      text: text,
      style: TextStyle(color: color, fontWeight: bold ? FontWeight.w700 : FontWeight.w400),
    );
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Container(
        key: const ValueKey('terminalPreview'),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: theme.background, borderRadius: BorderRadius.circular(14)),
        child: Text.rich(
          TextSpan(
            style: TextStyle(
              fontFamily: fontFamily,
              fontFamilyFallback: const ['JetBrainsMono'],
              fontSize: fontSize,
              height: lineHeight,
              color: theme.foreground,
            ),
            children: [
              span('deploy@web-01', theme.green, bold: true),
              span(':', theme.foreground),
              span('~/app', theme.blue, bold: true),
              span(r'$ ', theme.foreground),
              span('git status\n', theme.foreground),
              span('On branch ', theme.foreground),
              span('main\n', theme.cyan),
              span('modified:   ', theme.red),
              span('config/nginx.conf\n', theme.red),
              span('warning: ', theme.yellow, bold: true),
              span('2 files changed\n', theme.foreground),
              span('deploy@web-01', theme.green, bold: true),
              span(':', theme.foreground),
              span('~/app', theme.blue, bold: true),
              span(r'$ ', theme.foreground),
              span(' ', theme.foreground),
            ],
          ),
        ),
      ),
    );
  }
}
