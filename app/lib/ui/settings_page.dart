import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:xterm/xterm.dart';

import '../l10n/app_localizations.dart';
import '../settings/device_settings.dart';
import '../terminal/session_logs.dart';
import '../theme.dart';
import '../updates.dart';
import '../vault/biometric_unlock.dart';
import '../vault/command_store.dart';
import '../vault/models.dart';
import '../vault/take_back.dart';
import '../vault/vault.dart';
import 'about_settings.dart';
import 'account_page.dart';
import 'backup_page.dart';
import 'biometric_settings.dart';
import 'choice_card.dart';
import 'desktop_sidebar.dart';
import 'erase_vault_page.dart';
import 'file_settings.dart';
import 'grouped_list.dart';
import 'large_title_bar.dart';
import 'password_pages.dart';
import 'server_backups.dart';
import 'shortcut_settings.dart';
import 'teams_page.dart';
import 'terminal_settings.dart';
import 'terminal_appearance.dart';
import 'two_factor.dart';
import 'update_dialog.dart';

enum SettingsCategory {
  general,
  terminalLook,
  typing,
  connections,
  logs,
  files,
  security,
  password,
  account,
  team,
  backup,
  shortcuts,
  about,
}

String settingsTitle(AppLocalizations t, SettingsCategory category) => switch (category) {
  SettingsCategory.general => t.settingsGeneral,
  SettingsCategory.terminalLook => t.settingsTerminalLook,
  SettingsCategory.typing => t.settingsTyping,
  SettingsCategory.connections => t.connectionsTitle,
  SettingsCategory.logs => t.settingsLogs,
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
  SettingsCategory.terminalLook => Icons.palette_outlined,
  SettingsCategory.typing => Icons.text_fields_rounded,
  SettingsCategory.connections => Icons.terminal_rounded,
  SettingsCategory.logs => Icons.article_outlined,
  SettingsCategory.files => Icons.folder_outlined,
  SettingsCategory.security => Icons.shield_outlined,
  SettingsCategory.password => Icons.password_rounded,
  SettingsCategory.account => Icons.cloud_sync_outlined,
  SettingsCategory.team => Icons.groups_outlined,
  SettingsCategory.backup => Icons.save_alt_rounded,
  SettingsCategory.shortcuts => Icons.keyboard_outlined,
  SettingsCategory.about => Icons.info_outline_rounded,
};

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
    SettingsCategory.terminalLook => _SettingsForm(
      title: settingsTitle(AppLocalizations.of(context), c),
      draft: _draft,
      content: () => TerminalLookSettings(draft: _draft),
    ),
    SettingsCategory.typing => _SettingsForm(
      title: settingsTitle(AppLocalizations.of(context), c),
      draft: _draft,
      content: () => TypingSettings(draft: _draft, touch: _mobileOptions),
    ),
    SettingsCategory.connections => _SettingsForm(
      title: settingsTitle(AppLocalizations.of(context), c),
      draft: _draft,
      content: () => ConnectionSettings(draft: _draft),
    ),
    SettingsCategory.logs => _SettingsForm(
      title: settingsTitle(AppLocalizations.of(context), c),
      draft: _draft,
      content: () => LogSettings(draft: _draft, commands: widget.commands, logs: widget.logs),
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
            children: [
              if (widget.sync.vault.account != null) ServerBackups(services: widget.sync),
              BackupPanel(vault: widget.vault),
            ],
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
      appBar: largeTitleBar(context, t.settingsTitle),
      bottomNavigationBar: SaveBar(draft: _draft),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        children: [
          for (final (i, group) in _phoneGroups.indexed) ...[
            if (i > 0) const SizedBox(height: 22),
            GroupedList(
              children: [
                for (final category in _shownCategories)
                  if (group.contains(category))
                    ListTile(
                      key: ValueKey('settings-${category.name}'),
                      contentPadding: const EdgeInsetsDirectional.only(start: 14, end: 12),
                      leading: _leading(context, category, _ColouredIcon(category)),
                      title: Text(settingsTitle(t, category)),
                      trailing: Icon(Icons.chevron_right_rounded, color: c.muted),
                      onTap: () => _push(category),
                    ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

const _phoneGroups = [
  {
    SettingsCategory.general,
    SettingsCategory.terminalLook,
    SettingsCategory.typing,
    SettingsCategory.connections,
    SettingsCategory.logs,
    SettingsCategory.files,
  },
  {
    SettingsCategory.security,
    SettingsCategory.password,
    SettingsCategory.account,
    SettingsCategory.team,
    SettingsCategory.backup,
  },
  {SettingsCategory.shortcuts, SettingsCategory.about},
];

class _ColouredIcon extends StatelessWidget {
  const _ColouredIcon(this.category);

  final SettingsCategory category;

  @override
  Widget build(BuildContext context) => Container(
    width: 30,
    height: 30,
    decoration: BoxDecoration(
      color: switch (category) {
        SettingsCategory.terminalLook => const Color(0xFF334155),
        SettingsCategory.typing || SettingsCategory.security => const Color(0xFF2563EB),
        SettingsCategory.connections => const Color(0xFF16A34A),
        SettingsCategory.logs => const Color(0xFFEA7A0C),
        SettingsCategory.files => const Color(0xFF0891B2),
        SettingsCategory.password => const Color(0xFFB45309),
        SettingsCategory.account => const Color(0xFF0F766E),
        SettingsCategory.team => const Color(0xFFBE185D),
        SettingsCategory.general ||
        SettingsCategory.backup ||
        SettingsCategory.shortcuts ||
        SettingsCategory.about => const Color(0xFF6B7280),
      },
      borderRadius: BorderRadius.circular(8),
    ),
    child: Icon(settingsIcon(category), size: 19, color: Colors.white),
  );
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

class SettingLabel extends StatelessWidget {
  const SettingLabel(this.title, {super.key, this.help});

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
        SettingLabel(t.settingsLanguage),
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
        SettingLabel(t.settingsTheme),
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
        SettingLabel(t.settingsLook),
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
          SettingLabel(t.settingsHostList),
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
        SettingLabel(t.autoLockLabel, help: neverLockOption ? t.autoLockHelpComputer : t.autoLockHelp),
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
          SettingLabel(t.backgroundLockLabel, help: t.thisDeviceOnly),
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
