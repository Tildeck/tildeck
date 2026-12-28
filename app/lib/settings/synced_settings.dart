import '../theme.dart';
import '../vault/models.dart';
import '../vault/take_back.dart';
import '../vault/vault.dart';
import '../vault/when_unlocked.dart';
import 'device_settings.dart';

enum SyncedSetting {
  language(1, ['locale']),
  theme(2, ['theme']),
  look(3, ['palette']),
  confirmClose(4, ['confirm_close']),
  shortcuts(5, ['shortcuts']),
  terminalEditor(6, ['terminal_editor']),
  filesOnePane(7, ['files_one_pane']),
  hiddenFiles(8, ['files_show_hidden']),
  fileOrder(9, ['files_sort', 'files_reversed']);

  const SyncedSetting(this._number, this._keys);

  final int _number;
  final List<String> _keys;

  String get id => '00000000-0000-4000-8000-00000000010$_number';

  Map<String, Object?> _in(Map<String, Object?> json) => {
    for (final key in _keys)
      if (json.containsKey(key)) key: json[key],
  };
}

class SyncedSettings {
  SyncedSettings(this._vault, this._settings) {
    _settings.loaded.then((_) => _start()).ignore();
  }

  final PersonalVault _vault;
  final DeviceSettingsStore _settings;

  final _changedHere = <SyncedSetting>{};
  late Map<SyncedSetting, Map<String, Object?>> _here;
  var _stopped = false;

  static Map<SyncedSetting, Map<String, Object?>> _partsOf(DeviceSettings settings) {
    final json = settings.toJson();
    return {for (final setting in SyncedSetting.values) setting: setting._in(json)};
  }

  static final _untouched = [
    for (final palette in [ThemePalette.tildeck, ThemePalette.midnight]) _partsOf(DeviceSettings(palette: palette)),
  ];

  void _start() {
    if (_stopped) return;
    _here = _partsOf(_settings.value);
    _settings.addListener(_onSettings);
    _vault.addListener(_onVault);
    _onVault();
  }

  void stop() {
    _stopped = true;
    _settings.removeListener(_onSettings);
    _vault.removeListener(_onVault);
  }

  void _onSettings() {
    final now = _partsOf(_settings.value), before = _here;
    _here = now;
    if (_vault.status == VaultStatus.missing) return;
    _changedHere.addAll(SyncedSetting.values.where((setting) => !sameData(now[setting], before[setting])));
    _saveChanges().ignore();
  }

  AppSettingEntry _entryOf(SyncedSetting setting) => AppSettingEntry(id: setting.id, values: _here[setting]!);

  bool _isWorthOffering(SyncedSetting setting) =>
      !_vault.damaged.contains(setting.id) &&
      !_untouched.any((settings) => sameData(settings[setting], _here[setting]));

  void _onVault() {
    if (!_vault.isUnlocked) return;
    final saved = <String, Object?>{}, offered = <AppSettingEntry>[];
    for (final setting in SyncedSetting.values) {
      final entry = _vault.entry<VaultEntry>(setting.id);
      if (entry is AppSettingEntry && sameData(entry.values, _here[setting])) _changedHere.remove(setting);
      if (_changedHere.contains(setting)) continue;
      if (entry is AppSettingEntry) saved.addAll(setting._in(entry.values));
      if (entry == null && _isWorthOffering(setting)) offered.add(_entryOf(setting));
    }
    if (offered.isNotEmpty) _vault.putAll(const [], refreshed: offered).ignore();
    final settings = DeviceSettings.fromJson({..._settings.value.toJson(), ...saved});
    _here = _partsOf(settings);
    _settings.update(settings).ignore();
    _saveChanges().ignore();
  }

  Future<void> _saveChanges() async {
    if (!_vault.isUnlocked) return;
    final changes = [
      for (final setting in _changedHere)
        if (_vault.entry<VaultEntry>(setting.id) is! UnknownEntry) _entryOf(setting),
    ];
    if (changes.isNotEmpty) await _vault.putAllOrNone(changes);
  }
}
