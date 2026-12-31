import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'cloud/cloud_refresher.dart';
import 'files/transfers.dart';
import 'files/unfinished_downloads.dart';
import 'l10n/app_localizations.dart';
import 'platform/background_limits.dart';
import 'platform/biometric.dart';
import 'platform/device_key_chips.dart';
import 'platform/security_keys.dart';
import 'platform/network_return.dart';
import 'platform/open_link.dart';
import 'platform/window_security.dart';
import 'server_check.dart';
import 'settings/device_settings.dart';
import 'settings/synced_settings.dart';
import 'ssh/known_hosts.dart';
import 'ssh/quick_target.dart';
import 'ssh/reconnection.dart';
import 'ssh/silence_watch.dart';
import 'ssh/ssh_connector.dart';
import 'sync/account_service.dart';
import 'sync/relay_agents.dart';
import 'sync/sync_engine.dart';
import 'sync/sync_server.dart';
import 'terminal/session_logs.dart';
import 'teams/teams.dart';
import 'theme.dart';
import 'ui/account_page.dart';
import 'ui/security_key_dialog.dart';
import 'ui/phone_look.dart';
import 'ui/sessions_page.dart';
import 'ui/status_bar_style.dart';
import 'ui/vault_gate.dart';
import 'ui/window_frame.dart';
import 'update_installer.dart';
import 'updates.dart';
import 'vault/biometric_unlock.dart';
import 'vault/device_keys.dart';
import 'vault/password_rules.dart';
import 'vault/vault.dart';
import 'vault/vault_crypto.dart';
import 'vault/when_unlocked.dart';

Future<File> _supportFile(String name) async =>
    File('${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}$name');

Future<File> _settingsFile() async => Platform.isWindows
    ? File('${(await getApplicationCacheDirectory()).path}${Platform.pathSeparator}settings.json')
    : _supportFile('settings.json');

Future<Directory> _updateFolder() async =>
    Directory('${(await getTemporaryDirectory()).path}${Platform.pathSeparator}tildeck-update');

class TildeckApp extends StatefulWidget {
  const TildeckApp({
    super.key,
    this.vault,
    this.commonPasswords,
    this.checker,
    this.syncClient,
    this.connector,
    this.showKeyBar,
    this.initialLocale,
    this.initialThemeMode = ThemeMode.system,
    this.settings,
    this.biometricPlatform,
    this.deviceKeyChips,
    this.securityKeys,
    this.updates,
    this.link,
    this.logs,
    this.ownTitleBar,
  });

  final PersonalVault? vault;

  /// Null loads the built-in list from the app's assets.
  final CommonPasswords? commonPasswords;
  final ServerChecker? checker;

  /// The HTTP client for the sync server. Null uses a default one.
  final http.Client? syncClient;

  /// Null connects with host keys kept in the vault.
  final SshConnector? connector;

  /// The on-screen terminal key bar. Null shows it on Android only.
  final bool? showKeyBar;

  /// Null follows the device language.
  final Locale? initialLocale;
  final ThemeMode initialThemeMode;

  /// This device's settings. Null keeps them in the app support directory,
  /// starting from [initialLocale] and [initialThemeMode] until loaded; with
  /// a given [vault] (a test) they stay in memory.
  final DeviceSettingsStore? settings;

  /// The system's biometrics. Null uses the device's, except with a given
  /// [vault] (a test), which then has none.
  final BiometricPlatform? biometricPlatform;
  final DeviceKeyChips? deviceKeyChips;
  final SecurityKeys? securityKeys;

  final UpdateChecker? updates;
  final SessionLogs? logs;

  final String? link;

  final bool? ownTitleBar;

  @override
  State<TildeckApp> createState() => _TildeckAppState();
}

class _TildeckAppState extends State<TildeckApp> with WidgetsBindingObserver {
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  late UpdateChecker? _updates = widget.updates;
  late final _openedLink = ValueNotifier(
    QuickTarget.ofLink(widget.link ?? PlatformDispatcher.instance.defaultRouteName),
  );
  final _wantsUpdate = ValueNotifier(false);
  late final DeviceSettingsStore _settings =
      widget.settings ??
      DeviceSettingsStore(
        resolveFile: widget.vault == null ? _settingsFile : null,
        resolveEarlierFile: widget.vault == null ? () => _supportFile('settings.json') : null,
        initial: DeviceSettings(locale: widget.initialLocale, themeMode: widget.initialThemeMode),
      );
  late final ServerChecker _checker = widget.checker ?? ServerChecker();
  late final PersonalVault _vault =
      widget.vault ?? PersonalVault(crypto: VaultCrypto.load(), resolveFile: () => _supportFile('vault.json'));
  SyncServer _serverFor(String address) => SyncServer(address, client: widget.syncClient);
  late final SyncEngine _engine = SyncEngine(vault: _vault, serverFor: _serverFor);
  late final Teams _teams = Teams(_vault, _engine);
  SyncServices? _syncServices;

  /// Built once the common password list has loaded: new master passwords
  /// on the sync screens are checked against it.
  SyncServices _sync(CommonPasswords common) => _syncServices ??= SyncServices(
    vault: _vault,
    engine: _engine,
    accounts: AccountService(vault: _vault, engine: _engine),
    teams: _teams,
    checker: _checker,
    commonPasswords: common,
  );
  late final BiometricUnlock _biometrics = BiometricUnlock(
    _vault,
    widget.biometricPlatform ?? (widget.vault == null ? BiometricPlatform.device : null),
  );
  late final SyncedSettings _syncedSettings = SyncedSettings(_vault, _settings);
  late final DeviceKeys _deviceKeys = DeviceKeys.attach(
    _vault,
    widget.deviceKeyChips ?? (widget.vault == null ? DeviceKeyChips.device : null),
    _settings,
  );
  late final SecurityKeys? _securityKeys = widget.securityKeys ?? (widget.vault == null ? SecurityKeys.device : null);
  late final UnfinishedDownloads? _unfinished = widget.vault == null
      ? UnfinishedDownloads(TransferCenter.instance, resolveFile: () => _supportFile('unfinished_downloads.json'))
      : null;
  late final SessionLogs _logs =
      widget.logs ??
      SessionLogs(
        _vault,
        folder: widget.vault == null ? sessionLogsDirectory : null,
        keepDays: () async {
          await _settings.loaded;
          return _settings.value.sessionLogDays;
        },
      );
  final _networkReturn = NetworkReturn();
  static const _links = MethodChannel('tildeck/link');
  late final VaultKnownHosts _knownHosts = VaultKnownHosts(_vault);
  late final SshConnector _connector = widget.connector ?? SshConnector(knownHosts: _knownHosts);
  late final Future<CommonPasswords> _commonPasswords = widget.commonPasswords != null
      ? Future.value(widget.commonPasswords)
      : CommonPasswords.load(rootBundle);
  bool _importedLegacyKnownHosts = false;
  int? _logDays;
  ({DateTime at, int drops})? _left;

  @override
  void initState() {
    super.initState();
    _teams;
    CloudRefresher.of(_vault).pullFirst = () async {
      await _engine.sync();
      return _engine.problem == null;
    };
    CloudRefresher.of(_vault).start();
    _deviceKeys;
    _syncedSettings;
    _logs.shareAfterEachSyncOf(_engine);
    _logDays = _settings.value.sessionLogDays;
    RelayAgents.of(_vault).serverFor = _serverFor;
    if (_vault.status == VaultStatus.loading) _vault.load();
    _vault.addListener(_onVault);
    _settings.addListener(_onSettings);
    WidgetsBinding.instance.addObserver(this);
    _startUpdates();
    _unfinished?.start().ignore();
    if (widget.vault == null) _networkReturn.listen();
    _links.setMethodCallHandler((call) async => _openLink('${call.arguments}'));
  }

  Future<void> _startUpdates() async {
    await _settings.loaded;
    if (_updates == null && widget.vault == null) {
      final version = await UpdateChecker.versionOf(rootBundle);
      if (!mounted) return;
      final installer = UpdateInstaller.installedHere ? UpdateInstaller(folder: _updateFolder) : null;
      installer?.clear().ignore();
      setState(
        () => _updates = UpdateChecker(
          version: version,
          resolveFile: () => _supportFile('updates.json'),
          installer: installer,
        ),
      );
    }
    await _checkForUpdate();
  }

  Future<void> _checkForUpdate() async {
    final updates = _updates;
    if (updates == null || !(_settings.value.checkUpdates ?? updates.isRelease)) return;
    if (!await updates.checkIfDue() || !mounted) return;
    final messenger = _messenger.currentState;
    final context = _messenger.currentContext;
    if (messenger == null || context == null || !context.mounted) return;
    final t = AppLocalizations.of(context);
    messenger.showSnackBar(
      SnackBar(
        content: Text(t.updatesAvailable(updates.available!)),
        duration: const Duration(seconds: 10),
        persist: false,
        action: updates.setup == null
            ? SnackBarAction(label: t.openReleases, onPressed: () => openLinkOutside(releasesPage))
            : SnackBarAction(label: t.updateNow, onPressed: () => _wantsUpdate.value = true),
      ),
    );
  }

  @override
  Future<bool> didPushRouteInformation(RouteInformation route) async {
    return _openLink('${route.uri}');
  }

  bool _openLink(String link) {
    final target = QuickTarget.ofLink(link);
    if (target != null) _openedLink.value = target;
    return target != null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _engine.active = state == AppLifecycleState.resumed;
    if (state == AppLifecycleState.paused) _left = (at: clock.now(), drops: Reconnection.drops);
    if (state != AppLifecycleState.resumed) return;
    Reconnection.tryAllNow();
    _deviceKeys.checkSupport().ignore();
    CloudRefresher.of(_vault).refreshDue().ignore();
    _checkForUpdate();
    if (_left case final left?) {
      _left = null;
      _cameBack(left.at, dropsBefore: left.drops).ignore();
    }
  }

  Future<void> _cameBack(DateTime leftAt, {required int dropsBefore}) async {
    final keptAlive = clock.now().difference(leftAt) < SshConnector.defaultKeepAlive;
    final closed = !keptAlive && await SilenceWatch.closeSilent(within: const Duration(seconds: 5));
    if (!closed && Reconnection.drops == dropsBefore) return;
    if (_settings.value.toldBackgroundLimits || !await BackgroundLimits.apply()) return;
    await _vault.whenUnlocked();
    final context = _messenger.currentContext;
    if (!mounted || context == null || !context.mounted || _settings.value.toldBackgroundLimits) return;
    final t = AppLocalizations.of(context);
    _messenger.currentState?.showSnackBar(
      SnackBar(
        content: Text('${t.backgroundLimited}. ${t.backgroundLimitedHelp}'),
        duration: const Duration(seconds: 30),
        persist: false,
        action: SnackBarAction(label: t.open, onPressed: BackgroundLimits.openSettings),
      ),
    );
    await _settings.update(_settings.value.copyWith(toldBackgroundLimits: true));
  }

  /// Applies what the app itself does with this device's settings.
  void _onSettings() {
    setState(() {});
    WindowSecurity.setSecure(_settings.value.blockScreenshots);
    final days = _settings.value.sessionLogDays;
    if (days == _logDays) return;
    _logDays = days;
    _logs.deleteOld().ignore();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _settings.removeListener(_onSettings);
    _vault.removeListener(_onVault);
    _syncedSettings.stop();
    _deviceKeys.detach();
    CloudRefresher.of(_vault).stop();
    _teams.dispose();
    _engine.dispose();
    _unfinished?.dispose();
    _networkReturn.dispose();
    _links.setMethodCallHandler(null);
    _openedLink.dispose();
    _wantsUpdate.dispose();
    if (widget.logs == null) _logs.dispose();
    if (widget.vault == null) _vault.dispose();
    super.dispose();
  }

  Future<void> _startNewDevice() async {
    await _settings.loaded;
    final settings = _settings.value;
    if (settings.forwardsAtStart != null) return;
    await _settings.update(
      settings.copyWith(
        forwardsAtStart: const {},
        palette: settings == const DeviceSettings() ? ThemePalette.midnight : null,
      ),
    );
  }

  void _onVault() {
    if (_vault.status == VaultStatus.missing) _startNewDevice().ignore();
    if (_vault.status == VaultStatus.locked) {
      _messenger.currentState
        ?..clearSnackBars()
        ..removeCurrentSnackBar();
    }
    if (_vault.status != VaultStatus.unlocked || _importedLegacyKnownHosts || widget.vault != null) return;
    _importedLegacyKnownHosts = true;
    _supportFile('known_hosts.json').then(_knownHosts.importLegacyFile);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      scaffoldMessengerKey: _messenger,
      builder: (context, child) => PhoneLook(
        child: Builder(
          builder: (context) => StatusBarStyle(
            over: context.colors.page,
            child: UpdateScope(
              updates: _updates,
              child: SecurityKeysScope(
                keys: _securityKeys,
                child: widget.ownTitleBar ?? Platform.isWindows ? WindowFrame(child: child!) : child!,
              ),
            ),
          ),
        ),
      ),
      onGenerateTitle: (context) => AppLocalizations.of(context).appName,
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light, palette: _settings.value.palette),
      darkTheme: buildTheme(Brightness.dark, palette: _settings.value.palette),
      themeMode: _settings.value.themeMode,
      locale: _settings.value.locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: FutureBuilder<CommonPasswords>(
        future: _commonPasswords,
        builder: (context, snapshot) {
          final common = snapshot.data;
          if (common == null) return const Scaffold(body: Center(child: CircularProgressIndicator()));
          return VaultGate(
            vault: _vault,
            commonPasswords: common,
            sync: _sync(common),
            settings: _settings,
            biometrics: _biometrics,
            unlocked: (context) {
              final current = Localizations.localeOf(context);
              final dark = Theme.of(context).brightness == Brightness.dark;
              return SessionsPage(
                vault: _vault,
                connector: _connector,
                sync: _sync(common),
                showKeyBar: widget.showKeyBar ?? Platform.isAndroid,
                settings: _settings,
                biometrics: _biometrics,
                openedLink: _openedLink,
                wantsUpdate: _wantsUpdate,
                logs: _logs,
                onToggleLocale: () => _settings.update(
                  _settings.value.copyWith(
                    locale: () => current.languageCode == 'he' ? const Locale('en') : const Locale('he'),
                  ),
                ),
                onToggleTheme: () =>
                    _settings.update(_settings.value.copyWith(themeMode: dark ? ThemeMode.light : ThemeMode.dark)),
              );
            },
          );
        },
      ),
    );
  }
}
