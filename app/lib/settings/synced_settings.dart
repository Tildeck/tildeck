import '../theme.dart';
import '../vault/models.dart';
import '../vault/take_back.dart';
import '../vault/vault.dart';
import '../vault/when_unlocked.dart';
import 'device_settings.dart';

const _synced = {
  'locale',
  'theme',
  'palette',
  'confirm_close',
  'shortcuts',
  'terminal_editor',
  'files_one_pane',
  'files_show_hidden',
  'files_sort',
  'files_reversed',
};

class SyncedSettings {
  SyncedSettings(this._vault, this._settings) {
    _settings.loaded.then((_) => _start()).ignore();
  }

  final PersonalVault _vault;
  final DeviceSettingsStore _settings;

  final _changedHere = <String>{};
  late Map<String, Object?> _here;
  var _stopped = false;

  static Map<String, Object?> _syncedPart(DeviceSettings settings) => {
    for (final MapEntry(:key, :value) in settings.toJson().entries)
      if (_synced.contains(key)) key: value,
  };

  static final _untouched = [
    for (final palette in [ThemePalette.tildeck, ThemePalette.midnight]) _syncedPart(DeviceSettings(palette: palette)),
  ];

  void _start() {
    if (_stopped) return;
    _here = _syncedPart(_settings.value);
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
    final now = _syncedPart(_settings.value), before = _here;
    _here = now;
    if (_vault.status == VaultStatus.missing) return;
    _changedHere.addAll(now.keys.where((key) => !sameData(now[key], before[key])));
    _saveChanges().ignore();
  }

  Map<String, Object?>? get _everywhere => switch (_vault.entry<VaultEntry>(AppSettingsEntry.fixedId)) {
    _ when !_vault.isUnlocked => null,
    null => const {},
    AppSettingsEntry(:final settings) => settings,
    _ => null,
  };

  void _onVault() {
    final everywhere = _everywhere;
    if (everywhere == null) return;
    _changedHere.removeWhere((key) => everywhere.containsKey(key) && sameData(everywhere[key], _here[key]));
    final offered = {
      for (final MapEntry(:key, :value) in _here.entries)
        if (!everywhere.containsKey(key) &&
            !_changedHere.contains(key) &&
            !_untouched.any((settings) => sameData(settings[key], value)))
          key: value,
    };
    if (offered.isNotEmpty) {
      _vault
          .putAll(
            const [],
            refreshed: [
              AppSettingsEntry({...offered, ...everywhere}),
            ],
          )
          .ignore();
    }
    final settings = DeviceSettings.fromJson({
      ..._settings.value.toJson(),
      for (final MapEntry(:key, :value) in everywhere.entries)
        if (_synced.contains(key) && !_changedHere.contains(key)) key: value,
    });
    _here = _syncedPart(settings);
    _settings.update(settings).ignore();
    _saveChanges().ignore();
  }

  Future<void> _saveChanges() async {
    final everywhere = _everywhere;
    if (_changedHere.isEmpty || everywhere == null) return;
    await _vault.putAllOrNone([
      AppSettingsEntry({...everywhere, for (final key in _changedHere) key: _here[key]}),
    ]);
  }
}
