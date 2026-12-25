import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show mapEquals, setEquals;
import 'package:flutter/material.dart';

import '../files/folder_view.dart';
import '../one_at_a_time.dart';
import '../theme.dart';
import 'shortcuts.dart';

/// When the vault locks after the app goes to the background (Android).
enum BackgroundLock {
  immediately(Duration.zero),
  oneMinute(Duration(minutes: 1)),
  fiveMinutes(Duration(minutes: 5)),
  never(null);

  const BackgroundLock(this.after);

  /// Null: never.
  final Duration? after;
}

/// Settings that belong to this device, not to the vault: they are needed
/// before the vault opens, or make sense only here. Kept in a small file
/// beside the vault; nothing in it is secret.
@immutable
class DeviceSettings {
  const DeviceSettings({
    this.locale,
    this.themeMode = ThemeMode.system,
    this.palette = ThemePalette.tildeck,
    this.backgroundLock = BackgroundLock.oneMinute,
    this.neverAutoLock = false,
    this.blockScreenshots = false,
    this.sessionLogs = true,
    this.sessionLogDays = usualSessionLogDays,
    this.confirmClose = true,
    this.shortcuts = const AppShortcuts(),
    this.checkUpdates,
    this.downloadFolder,
    this.downloadFolderName,
    this.openWith = const {},
    this.terminalEditor,
    this.filesSplit = 0.5,
    this.filesOnePane = false,
    this.filesView = const FolderView(),
    this.textEditor,
    this.forwardsAtStart,
    this.deviceKeys = const {},
    this.toldBackgroundLimits = false,
    this.sidebarCollapsed = false,
    this.sidePanelWidth = usualSidePanelWidth,
    this.localShell,
    this.localShellProgram,
    this.localShellArguments = '',
  });

  /// Null follows the device language.
  final Locale? locale;
  final ThemeMode themeMode;

  /// The app's look; [themeMode] picks its light or dark side.
  final ThemePalette palette;
  final BackgroundLock backgroundLock;
  final bool neverAutoLock;

  /// Android: keeps the app out of screenshots, screen recordings, and the
  /// recent apps preview.
  final bool blockScreenshots;

  final bool sessionLogs;
  final int? sessionLogDays;

  static const sessionLogDayChoices = [7, 30, 90, 365];
  static const usualSessionLogDays = 30;

  final bool confirmClose;
  final AppShortcuts shortcuts;
  final bool? checkUpdates;
  final String? downloadFolder;
  final String? downloadFolderName;

  final Map<String, String> openWith;
  final String? terminalEditor;

  final double filesSplit;
  final bool filesOnePane;
  final FolderView filesView;
  final String? textEditor;

  final Set<String>? forwardsAtStart;
  final Map<String, String> deviceKeys;
  final bool toldBackgroundLimits;

  final bool sidebarCollapsed;
  final double sidePanelWidth;

  static const usualSidePanelWidth = 340.0;
  static const narrowestSidePanel = 280.0;
  static const widestSidePanel = 720.0;

  final String? localShell;
  final String? localShellProgram;
  final String localShellArguments;

  DeviceSettings copyWith({
    Locale? Function()? locale,
    ThemeMode? themeMode,
    ThemePalette? palette,
    BackgroundLock? backgroundLock,
    bool? neverAutoLock,
    bool? blockScreenshots,
    bool? sessionLogs,
    int? Function()? sessionLogDays,
    bool? confirmClose,
    AppShortcuts? shortcuts,
    bool? checkUpdates,
    String? Function()? downloadFolder,
    String? Function()? downloadFolderName,
    Map<String, String>? openWith,
    String? Function()? terminalEditor,
    double? filesSplit,
    bool? filesOnePane,
    FolderView? filesView,
    String? Function()? textEditor,
    Set<String>? forwardsAtStart,
    Map<String, String>? deviceKeys,
    bool? toldBackgroundLimits,
    bool? sidebarCollapsed,
    double? sidePanelWidth,
    String? Function()? localShell,
    String? Function()? localShellProgram,
    String? localShellArguments,
  }) => DeviceSettings(
    locale: locale != null ? locale() : this.locale,
    themeMode: themeMode ?? this.themeMode,
    palette: palette ?? this.palette,
    backgroundLock: backgroundLock ?? this.backgroundLock,
    neverAutoLock: neverAutoLock ?? this.neverAutoLock,
    blockScreenshots: blockScreenshots ?? this.blockScreenshots,
    sessionLogs: sessionLogs ?? this.sessionLogs,
    sessionLogDays: sessionLogDays != null ? sessionLogDays() : this.sessionLogDays,
    confirmClose: confirmClose ?? this.confirmClose,
    shortcuts: shortcuts ?? this.shortcuts,
    checkUpdates: checkUpdates ?? this.checkUpdates,
    downloadFolder: downloadFolder != null ? downloadFolder() : this.downloadFolder,
    downloadFolderName: downloadFolderName != null ? downloadFolderName() : this.downloadFolderName,
    openWith: openWith ?? this.openWith,
    terminalEditor: terminalEditor != null ? terminalEditor() : this.terminalEditor,
    filesSplit: filesSplit ?? this.filesSplit,
    filesOnePane: filesOnePane ?? this.filesOnePane,
    filesView: filesView ?? this.filesView,
    textEditor: textEditor != null ? textEditor() : this.textEditor,
    forwardsAtStart: forwardsAtStart ?? this.forwardsAtStart,
    deviceKeys: deviceKeys ?? this.deviceKeys,
    toldBackgroundLimits: toldBackgroundLimits ?? this.toldBackgroundLimits,
    sidebarCollapsed: sidebarCollapsed ?? this.sidebarCollapsed,
    sidePanelWidth: sidePanelWidth ?? this.sidePanelWidth,
    localShell: localShell != null ? localShell() : this.localShell,
    localShellProgram: localShellProgram != null ? localShellProgram() : this.localShellProgram,
    localShellArguments: localShellArguments ?? this.localShellArguments,
  );

  DeviceSettings withStateOf(DeviceSettings now) => copyWith(
    filesSplit: now.filesSplit,
    filesOnePane: now.filesOnePane,
    filesView: now.filesView,
    forwardsAtStart: now.forwardsAtStart,
    deviceKeys: now.deviceKeys,
    toldBackgroundLimits: now.toldBackgroundLimits,
  );

  Map<String, Object?> toJson() => {
    'locale': locale?.languageCode,
    'theme': themeMode.name,
    'palette': palette.name,
    'background_lock': backgroundLock.name,
    'never_auto_lock': neverAutoLock,
    'block_screenshots': blockScreenshots,
    'record_sessions': sessionLogs,
    'session_log_days': sessionLogDays ?? 0,
    'confirm_close': confirmClose,
    'shortcuts': shortcuts.toJson(),
    'check_updates': ?checkUpdates,
    'download_folder': downloadFolder,
    'download_folder_name': downloadFolderName,
    'open_with': openWith,
    'terminal_editor': terminalEditor,
    'files_split': filesSplit,
    'files_one_pane': filesOnePane,
    'files_show_hidden': filesView.showHidden,
    'files_sort': filesView.sortBy.name,
    'files_reversed': filesView.reversed,
    'text_editor': textEditor,
    'forwards_at_start': ?forwardsAtStart?.toList(),
    if (deviceKeys.isNotEmpty) 'device_keys': deviceKeys,
    'told_background_limits': toldBackgroundLimits,
    'sidebar_collapsed': sidebarCollapsed,
    'side_panel_width': sidePanelWidth,
    'local_shell': localShell,
    'local_shell_program': localShellProgram,
    'local_shell_arguments': localShellArguments,
  };

  DeviceSettings editedOnto(DeviceSettings latest, {required DeviceSettings since}) {
    final mine = toJson(), before = since.toJson();
    return fromJson({
      ...latest.toJson(),
      for (final key in {...mine.keys, ...before.keys})
        if (jsonEncode(mine[key]) != jsonEncode(before[key])) key: mine[key],
    });
  }

  static DeviceSettings fromJson(Map<String, dynamic> json) {
    T? named<T extends Enum>(List<T> values, Object? name) => values.where((v) => v.name == name).firstOrNull;
    final code = json['locale'];
    return DeviceSettings(
      locale: code == 'he' || code == 'en' ? Locale(code as String) : null,
      themeMode: named(ThemeMode.values, json['theme']) ?? ThemeMode.system,
      palette: named(ThemePalette.values, json['palette']) ?? ThemePalette.tildeck,
      backgroundLock: named(BackgroundLock.values, json['background_lock']) ?? BackgroundLock.oneMinute,
      neverAutoLock: json['never_auto_lock'] == true,
      blockScreenshots: json['block_screenshots'] == true,
      sessionLogs: json['record_sessions'] != false,
      sessionLogDays: switch (json['session_log_days']) {
        final int days when sessionLogDayChoices.contains(days) => days,
        0 => null,
        _ => _keptLogsForeverBefore(json) ? null : usualSessionLogDays,
      },
      confirmClose: json['confirm_close'] != false,
      shortcuts: AppShortcuts.fromJson(json['shortcuts']),
      checkUpdates: json['check_updates'] is bool ? json['check_updates'] as bool : null,
      downloadFolder: json['download_folder'] is String ? json['download_folder'] as String : null,
      downloadFolderName: json['download_folder_name'] is String ? json['download_folder_name'] as String : null,
      openWith: {
        if (json['open_with'] case final Map<String, dynamic> programs)
          for (final MapEntry(:key, :value) in programs.entries)
            if (value is String) key: value,
      },
      terminalEditor: json['terminal_editor'] is String ? json['terminal_editor'] as String : null,
      filesSplit: switch (json['files_split']) {
        final num share => share.toDouble().clamp(0.2, 0.8),
        _ => 0.5,
      },
      filesOnePane: json['files_one_pane'] == true,
      filesView: FolderView(
        showHidden: json['files_show_hidden'] == true,
        sortBy: named(SortBy.values, json['files_sort']) ?? SortBy.name,
        reversed: json['files_reversed'] == true,
      ),
      textEditor: json['text_editor'] is String ? json['text_editor'] as String : null,
      forwardsAtStart: switch (json['forwards_at_start']) {
        final List<dynamic> ids => ids.whereType<String>().toSet(),
        _ => null,
      },
      deviceKeys: {
        if (json['device_keys'] case final Map<String, dynamic> keys)
          for (final MapEntry(:key, :value) in keys.entries)
            if (value is String) key: value,
      },
      toldBackgroundLimits: json['told_background_limits'] == true,
      sidebarCollapsed: json['sidebar_collapsed'] == true,
      sidePanelWidth: switch (json['side_panel_width']) {
        final num width => width.toDouble().clamp(narrowestSidePanel, widestSidePanel),
        _ => usualSidePanelWidth,
      },
      localShell: json['local_shell'] is String ? json['local_shell'] as String : null,
      localShellProgram: json['local_shell_program'] is String ? json['local_shell_program'] as String : null,
      localShellArguments: json['local_shell_arguments'] is String ? json['local_shell_arguments'] as String : '',
    );
  }

  static bool _keptLogsForeverBefore(Map<String, dynamic> json) =>
      !json.containsKey('record_sessions') && json['session_logs'] == true;

  @override
  bool operator ==(Object other) =>
      other is DeviceSettings &&
      other.locale == locale &&
      other.themeMode == themeMode &&
      other.palette == palette &&
      other.backgroundLock == backgroundLock &&
      other.neverAutoLock == neverAutoLock &&
      other.blockScreenshots == blockScreenshots &&
      other.sessionLogs == sessionLogs &&
      other.sessionLogDays == sessionLogDays &&
      other.confirmClose == confirmClose &&
      other.shortcuts == shortcuts &&
      other.checkUpdates == checkUpdates &&
      other.downloadFolder == downloadFolder &&
      other.downloadFolderName == downloadFolderName &&
      mapEquals(other.openWith, openWith) &&
      other.terminalEditor == terminalEditor &&
      other.filesSplit == filesSplit &&
      other.filesOnePane == filesOnePane &&
      other.filesView == filesView &&
      other.textEditor == textEditor &&
      setEquals(other.forwardsAtStart, forwardsAtStart) &&
      mapEquals(other.deviceKeys, deviceKeys) &&
      other.toldBackgroundLimits == toldBackgroundLimits &&
      other.sidebarCollapsed == sidebarCollapsed &&
      other.sidePanelWidth == sidePanelWidth &&
      other.localShell == localShell &&
      other.localShellProgram == localShellProgram &&
      other.localShellArguments == localShellArguments;

  @override
  int get hashCode => Object.hashAll([
    locale,
    themeMode,
    palette,
    backgroundLock,
    neverAutoLock,
    blockScreenshots,
    sessionLogs,
    sessionLogDays,
    confirmClose,
    shortcuts,
    checkUpdates,
    downloadFolder,
    downloadFolderName,
    Object.hashAllUnordered(openWith.keys),
    terminalEditor,
    Object.hash(filesSplit, filesOnePane, sidebarCollapsed, sidePanelWidth),
    localShell,
    localShellProgram,
    localShellArguments,
    filesView,
    textEditor,
    forwardsAtStart?.length,
    Object.hashAllUnordered(deviceKeys.keys),
    toldBackgroundLimits,
  ]);
}

/// This device's settings, loaded once and written on every change.
class DeviceSettingsStore extends ChangeNotifier {
  DeviceSettingsStore({this.resolveFile, this.resolveEarlierFile, DeviceSettings initial = const DeviceSettings()})
    : _value = initial;

  /// Null keeps the settings in memory only (tests).
  final Future<File> Function()? resolveFile;

  final Future<File> Function()? resolveEarlierFile;
  DeviceSettings _value;

  DeviceSettings get value => _value;

  late final Future<void> loaded = load();

  /// Reads the file; a missing or unreadable file leaves the defaults.
  Future<void> load() async {
    final resolve = resolveFile;
    if (resolve == null) return;
    try {
      var file = await resolve();
      if (!await file.exists()) file = await resolveEarlierFile?.call() ?? file;
      if (!await file.exists()) return;
      final json = jsonDecode(await file.readAsString());
      if (json is Map<String, dynamic>) {
        _value = DeviceSettings.fromJson(json);
        notifyListeners();
      }
    } on FormatException {
      _deleteNoLogs();
    } on FileSystemException {
      _deleteNoLogs();
    }
  }

  void _deleteNoLogs() => _value = _value.copyWith(sessionLogDays: () => null);

  final _writes = OneAtATime();
  DeviceSettings? _notOnDisk;

  Future<void> update(DeviceSettings value) async {
    if (value != _value) {
      _notOnDisk = _value = value;
      notifyListeners();
    }
    final resolve = resolveFile;
    if (resolve != null && _notOnDisk != null) await _writes.run(() => _write(resolve, _notOnDisk));
  }

  Future<void> updateOnceWritten(DeviceSettings Function(DeviceSettings now) change) async {
    final resolve = resolveFile;
    if (resolve == null) return update(change(_value));
    await _writes.run(() async {
      DeviceSettings now, changed;
      do {
        now = _value;
        changed = change(now);
        if (changed == now && _notOnDisk == null) return;
        await _write(resolve, changed);
      } while (_value != now);
      _notOnDisk = null;
      _value = changed;
      notifyListeners();
    });
  }

  Future<void> _write(Future<File> Function() resolve, DeviceSettings? value) async {
    if (value == null) return;
    final file = await resolve();
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(jsonEncode(value.toJson()), flush: true);
    await temp.rename(file.path);
    if (_notOnDisk == value) _notOnDisk = null;
  }
}
