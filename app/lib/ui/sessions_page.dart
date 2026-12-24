import 'dart:async';
import 'dart:io';
import 'dart:math' show sqrt;
import 'dart:ui' show AppExitResponse, AppExitType;

import 'package:dartssh2/dartssh2.dart' show SSHClient, SSHUserInfoPrompt, SftpClient;
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../files/files_platform.dart';
import '../files/transfers.dart';
import '../l10n/app_localizations.dart';
import '../logo.dart';
import '../platform/background_connections.dart';
import '../settings/device_settings.dart';
import '../ssh/file_browser.dart';
import '../ssh/history_recorder.dart';
import '../ssh/known_hosts.dart';
import '../ssh/port_forwarding.dart';
import '../ssh/quick_target.dart';
import '../ssh/shared_connection.dart';
import '../ssh/ssh_connector.dart';
import '../ssh/terminal_session.dart';
import '../terminal/session_log.dart';
import '../terminal/session_logs.dart';
import '../terminal/session_marks.dart';
import '../terminal/terminal_options.dart';
import '../terminal/terminal_themes.dart' show defaultFontSize;
import '../theme.dart';
import '../vault/biometric_unlock.dart';
import '../vault/command_store.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import '../vault/when_unlocked.dart';
import 'account_page.dart';
import 'command_history.dart';
import 'command_palette.dart';
import 'connect_host.dart';
import 'connections_page.dart';
import 'desktop_sidebar.dart';
import 'drop_files.dart';
import 'edit_failed_host.dart';
import 'file_dialogs.dart';
import 'files_page.dart';
import 'history_page.dart';
import 'host_key_dialog.dart';
import 'hosts_page.dart';
import 'identities_page.dart';
import 'key_bar_editor.dart';
import 'keys_page.dart';
import 'keep_size.dart';
import 'known_hosts_page.dart';
import 'login_prompt_dialog.dart';
import 'logs_page.dart';
import 'pane_grid.dart';
import 'paste_dialog.dart';
import 'port_forwards_page.dart';
import 'quick_connect.dart';
import 'save_after_connecting.dart';
import 'server_picker.dart';
import 'session_bar.dart';
import 'session_dialogs.dart';
import 'session_tab.dart';
import 'settings_page.dart';
import 'sign_in_form.dart';
import 'snippets_page.dart';
import 'tab_strip.dart';
import 'terminal_appearance.dart';
import 'terminal_panel.dart';
import 'terminal_side_panel.dart';
import 'transfers_view.dart';
import 'update_dialog.dart';
import 'vault_sections.dart';

class SessionsPage extends StatefulWidget {
  const SessionsPage({
    super.key,
    required this.vault,
    required this.connector,
    required this.sync,
    required this.showKeyBar,
    required this.onToggleLocale,
    required this.onToggleTheme,
    required this.settings,
    this.biometrics,
    required this.openedLink,
    required this.wantsUpdate,
    required this.logs,
  });

  final Vault vault;
  final SshConnector connector;
  final SyncServices sync;
  final DeviceSettingsStore settings;
  final BiometricUnlock? biometrics;
  final ValueNotifier<QuickTarget?> openedLink;
  final ValueNotifier<bool> wantsUpdate;
  final SessionLogs logs;
  final bool showKeyBar;
  final VoidCallback onToggleLocale;
  final VoidCallback onToggleTheme;

  @override
  State<SessionsPage> createState() => _SessionsPageState();
}

enum _TabAction {
  rename,
  duplicate,
  reconnect,
  files,
  terminal,
  find,
  clear,
  appearance,
  commands,
  broadcast,
  newConnection,
  close,
  closeOthers,
  saveWorkspace,
}

class _SessionsPageState extends State<SessionsPage> {
  static const _splitMinWidth = 840.0;
  static const _labelledActionsMinWidth = 1180.0;
  static const _maxPanes = 16;
  static final _dropSupported = Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  final _tabs = <SessionTab>[];
  final _tabCount = ValueNotifier(0);
  SessionTab? _current;
  DeskSection _section = DeskSection.hosts;

  final _split = <SessionTab>[];
  bool _grid = false;
  bool _broadcast = false;
  TerminalTab? _dragOver;
  SidePanelView? _side;

  final _forwards = ForwardManager();
  final _connectedAddresses = <String>{};
  late final _commands = CommandStore(widget.vault);
  final _background = BackgroundConnections();
  final _hostSearch = FocusNode(debugLabel: 'hostSearch');
  late final AppLifecycleListener _lifecycle;

  PreferencesEntry _prefs = const PreferencesEntry();
  List<SnippetEntry> _snippets = const [];
  bool _onTop = true;
  bool _confirming = false;
  bool _reporting = false;
  TerminalTab? _typingIn;

  Iterable<TerminalTab> get _terminals => _tabs.whereType<TerminalTab>();

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    _lifecycle = AppLifecycleListener(onHide: () => _commands.save().ignore(), onExitRequested: _exitRequested);
    widget.vault.addListener(_vaultChanged);
    _forwards.addListener(_forwardsChanged);
    TransferCenter.instance.addListener(_reportConnections);
    _background.onDisconnectAll = _disconnectAll;
    widget.connector
      ..askLogin = _askLogin
      ..keepAlive = _keepAlive;
    _readVault();
    WidgetsBinding.instance.addPostFrameCallback((_) => _startForwards());
    widget.openedLink.addListener(_fillFromLink);
    WidgetsBinding.instance.addPostFrameCallback((_) => _fillFromLink());
    widget.wantsUpdate.addListener(_showUpdate);
    widget.settings.addListener(_stopLogsWhenOff);
    WidgetsBinding.instance.addPostFrameCallback((_) => _showUpdate());
  }

  Future<void> _showUpdate() async {
    if (!widget.wantsUpdate.value) return;
    await widget.vault.whenUnlocked();
    if (!mounted || !widget.wantsUpdate.value) return;
    widget.wantsUpdate.value = false;
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => _settingsPage(initial: SettingsCategory.about)));
  }

  Future<void> _fillFromLink() async {
    final address = widget.openedLink.value;
    if (address == null) return;
    await widget.vault.whenUnlocked();
    if (!mounted || widget.openedLink.value != address) return;
    widget.openedLink.value = null;
    await showQuickConnect(
      context,
      widget.vault,
      asDialog: isDesktopLayout(context),
      address: address,
      onConnect: _open,
    );
  }

  @override
  void dispose() {
    _background
      ..onDisconnectAll = null
      ..hide().ignore();
    widget.vault.removeListener(_vaultChanged);
    widget.openedLink.removeListener(_fillFromLink);
    widget.wantsUpdate.removeListener(_showUpdate);
    widget.settings.removeListener(_stopLogsWhenOff);
    _forwards.removeListener(_forwardsChanged);
    for (final tab in _tabs) {
      tab.changes.removeListener(_reportConnections);
      tab.dispose();
    }
    TransferCenter.instance
      ..removeListener(_reportConnections)
      ..cancelAll().ignore();
    _releaseHostsOfRules();
    _forwards.dispose();
    _commands.dispose();
    _lifecycle.dispose();
    _hostSearch.dispose();
    _tabCount.dispose();
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  void _readVault() {
    if (!widget.vault.isUnlocked) return;
    _prefs = widget.vault.preferences;
    _snippets = widget.vault.snippets;
    for (final tab in _terminals) {
      tab.session.autoReconnect = TerminalOptions.of(_prefs).autoReconnect;
    }
  }

  void _vaultChanged() => setState(_readVault);

  Duration? _keepAlive() {
    final seconds = _prefs.keepAliveSeconds ?? PreferencesEntry.defaultKeepAliveSeconds;
    return seconds == 0 ? null : Duration(seconds: seconds);
  }

  void _forwardsChanged() {
    if (_forwards.running == 0) _releaseHostsOfRules();
    _reportConnections();
  }

  void _releaseHostsOfRules() {
    _connectedAddresses.forEach(widget.connector.knownHosts.release);
    _connectedAddresses.clear();
  }

  void _add(SessionTab tab, {SessionTab? after}) {
    setState(() {
      _tabs.insert(after == null ? _tabs.length : _tabs.indexOf(after) + 1, tab);
      _current = tab;
    });
    _tabCount.value = _tabs.length;
    tab.changes.addListener(_reportConnections);
    _reportConnections();
  }

  void _select(SessionTab? tab) => setState(() => _current = tab);

  void _showSection(DeskSection section) => setState(() {
    _section = section;
    _current = null;
  });

  void _newConnection() {
    _showSection(DeskSection.hosts);
    WidgetsBinding.instance.addPostFrameCallback((_) => _hostSearch.requestFocus());
  }

  void _cycle(int step) {
    final places = [null, ..._tabs];
    _select(places[(places.indexOf(_current) + step) % places.length]);
  }

  void _swipe(int step) {
    final current = _current;
    if (current != null) _select(_tabs[(_tabs.indexOf(current) + step) % _tabs.length]);
  }

  void _goToTab(int number) {
    if (_tabs.isEmpty) return;
    if (number == 9) return _select(_tabs.last);
    if (number <= _tabs.length) _select(_tabs[number - 1]);
  }

  void _move(SessionTab tab, SessionTab beside, {required bool after}) => setState(() {
    _tabs.remove(tab);
    _tabs.insert(_tabs.indexOf(beside) + (after ? 1 : 0), tab);
  });

  Future<void> _close(List<SessionTab> closing) async {
    final interrupted = closing.where((tab) => tab.closingInterrupts).toList();
    if (interrupted.isNotEmpty) {
      final t = AppLocalizations.of(context);
      final names = interrupted.take(5).map((tab) => tab.title).join(', ');
      final sure = await _confirm(
        title: t.closeSessionsTitle(interrupted.length),
        body: t.closeSessionsBody(interrupted.length > 5 ? '$names...' : names),
        action: t.closeSession,
      );
      if (!sure || !mounted) return;
    }
    final desktop = isDesktopLayout(context);
    final closed = closing.where(_tabs.contains).toList();
    setState(() {
      for (final tab in closed) {
        final place = _tabs.indexOf(tab);
        _tabs.removeAt(place);
        _split.remove(tab);
        if (_current == tab) _current = desktop && _tabs.isNotEmpty ? _tabs[place == 0 ? 0 : place - 1] : null;
      }
      if (_panes.length < 2) _grid = false;
    });
    for (final tab in closed) {
      tab.changes.removeListener(_reportConnections);
      tab.dispose();
    }
    _tabCount.value = _tabs.length;
    _reportConnections();
  }

  Future<bool> _confirm({required String title, required String body, required String action}) async {
    if (!widget.settings.value.confirmClose) return true;
    if (_confirming) return false;
    _confirming = true;
    try {
      final answer = await askToClose(context, title: title, body: body, action: action);
      if (answer == null) return false;
      if (!answer.askAgain) await widget.settings.update(widget.settings.value.copyWith(confirmClose: false));
      return true;
    } finally {
      _confirming = false;
    }
  }

  Future<AppExitResponse> _exitRequested() async {
    final interrupted = _tabs.where((tab) => tab.closingInterrupts).toList();
    final count = interrupted.length + _transferringBesides(interrupted).length + _forwards.running;
    final unsaved = _unsavedFiles;
    final t = AppLocalizations.of(context);
    final sure = unsaved.isNotEmpty
        ? await _confirmDiscard(unsaved)
        : count == 0 || await _confirm(title: t.quitTitle, body: t.quitBody(count), action: t.closeSession);
    if (!sure) return AppExitResponse.cancel;
    await _windDown();
    return AppExitResponse.exit;
  }

  Set<String> get _unsavedFiles => {
    for (final tab in _tabs.whereType<FilesTab>())
      for (final server in {tab.browser, ...tab.browser.shownServers}) ...server.unsaved,
  };

  Future<void> _windDown() async {
    await _commands.save();
    await TransferCenter.instance.cancelAll().timeout(const Duration(seconds: 3), onTimeout: () {});
    await Future.wait([
      for (final tab in _terminals) tab.session.endMosh(),
    ]).timeout(const Duration(seconds: 1), onTimeout: () => const []);
  }

  OpenWork _openWork() {
    final open = _openTabs;
    return (
      connections: [
        for (final tab in open) tab.title,
        for (final connection in _transferringBesides(open)) connection.label,
        if (_forwards.running > 0) AppLocalizations.of(context).updateForwards(_forwards.running),
      ],
      unsaved: _unsavedFiles.toList(),
    );
  }

  Future<void> _closeApp() async {
    await _windDown();
    await ServicesBinding.instance.exitApplication(AppExitType.required);
  }

  Future<bool> _confirmDiscard(Set<String> names) async {
    if (_confirming) return false;
    _confirming = true;
    try {
      return await confirmDiscard(context, names.join(', '));
    } finally {
      _confirming = false;
    }
  }

  List<TransferConnection> _transferringBesides(Iterable<SessionTab> tabs) {
    final counted = {for (final tab in tabs) ...tab.connections};
    final found = <Object, TransferConnection>{};
    for (final transfer in TransferCenter.instance.transfers.where((t) => t.active || t.reconnecting)) {
      for (final (:label, :store) in transfer.servers) {
        final connection = store.connection;
        if (counted.contains(connection)) continue;
        found[connection] = (label: label, transfers: (found[connection]?.transfers ?? 0) + 1);
      }
    }
    return found.values.toList();
  }

  List<SessionTab> get _openTabs {
    final terminals = _terminals.where((tab) => tab.open).toList();
    final counted = {for (final tab in terminals) ...tab.connections};
    final files = [
      for (final tab in _tabs.whereType<FilesTab>())
        if (tab.open && tab.connections.where(counted.add).toList().isNotEmpty) tab,
    ];
    return [...terminals, ...files];
  }

  void _reportConnections() {
    if (_reporting) return;
    _reporting = true;
    scheduleMicrotask(() {
      _reporting = false;
      if (!mounted) return;
      final open = _openTabs;
      _background
          .update(
            AppLocalizations.of(context),
            sessions: [
              for (final tab in open) tab.title,
              for (final connection in _transferringBesides(open)) connection.label,
            ],
            forwards: _forwards.running,
          )
          .ignore();
      if (_forwards.working || open.any((tab) => tab.state == SessionState.connected)) {
        _background.askForNotifications().ignore();
      }
    });
  }

  void _disconnectAll() {
    _forwards.stopAll().ignore();
    for (final tab in _terminals.where((tab) => tab.open)) {
      tab.session.disconnect();
    }
    TransferCenter.instance.disconnectAll();
    for (final tab in _tabs.whereType<FilesTab>()) {
      tab.disconnect();
    }
  }

  void _wireBroadcast() {
    final sessions = [for (final tab in _terminals) tab.session];
    if (sessions.length < 2) _broadcast = false;
    for (final session in sessions) {
      session.alsoTypedIn = _broadcast ? [...sessions.where((other) => other != session)] : const [];
    }
  }

  static const _digits = [
    PhysicalKeyboardKey.digit1,
    PhysicalKeyboardKey.digit2,
    PhysicalKeyboardKey.digit3,
    PhysicalKeyboardKey.digit4,
    PhysicalKeyboardKey.digit5,
    PhysicalKeyboardKey.digit6,
    PhysicalKeyboardKey.digit7,
    PhysicalKeyboardKey.digit8,
    PhysicalKeyboardKey.digit9,
  ];

  Map<ShortcutActivator, VoidCallback> get _keys => {
    const SingleActivator(LogicalKeyboardKey.keyT, control: true, shift: true): _newConnection,
    const SingleActivator(LogicalKeyboardKey.keyW, control: true, shift: true): () {
      if (_current case final tab?) _close([tab]);
    },
    const SingleActivator(LogicalKeyboardKey.tab, control: true): () => _cycle(1),
    const SingleActivator(LogicalKeyboardKey.tab, control: true, shift: true): () => _cycle(-1),
    const SingleActivator(LogicalKeyboardKey.keyL, control: true, shift: true): widget.vault.lock,
    const SingleActivator(LogicalKeyboardKey.slash, control: true): () => showShortcuts(context),
    const SingleActivator(LogicalKeyboardKey.keyP, control: true, shift: true): _openPalette,
    const SingleActivator(LogicalKeyboardKey.keyS, control: true, shift: true): _toggleSnippets,
  };

  void _toggleSnippets() {
    final current = _current;
    if (current is! TerminalTab) return;
    if (!isDesktopLayout(context)) {
      _runSnippet(current.session);
    } else {
      setState(() => _side = _side == null ? SidePanelView.snippets : null);
    }
  }

  void _showSide(SidePanelView view) => setState(() => _side = _side == view ? null : view);

  bool _onKey(KeyEvent event) {
    if (event is! KeyDownEvent || !mounted || !_onTop || !widget.vault.isUnlocked) return false;
    final action = _shortcutFor(event);
    action?.call();
    return action != null;
  }

  VoidCallback? _shortcutFor(KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    final altGr = keyboard.isLogicalKeyPressed(LogicalKeyboardKey.altRight);
    if (keyboard.isControlPressed && keyboard.isAltPressed && !keyboard.isShiftPressed && !altGr) {
      final digit = _digits.indexOf(event.physicalKey);
      return digit < 0 ? null : () => _goToTab(digit + 1);
    }
    for (final MapEntry(key: activator, value: action) in _keys.entries) {
      if (activator.accepts(event, keyboard)) return action;
    }
    return null;
  }

  Future<bool> _askHostKey({
    required ConnectionTarget target,
    required KnownHost presented,
    required HostKeyStatus status,
    KnownHost? previous,
  }) async => mounted
      ? showHostKeyDialog(context, target: target, presented: presented, status: status, previous: previous)
      : false;

  Future<List<String>?> _askLogin({
    required ConnectionTarget target,
    required String name,
    required String instruction,
    required List<SSHUserInfoPrompt> prompts,
  }) async => mounted
      ? showLoginPromptDialog(context, target: target, name: name, instruction: instruction, prompts: prompts)
      : null;

  void _keepKnowing(ConnectionTarget target) {
    final addresses = '${target.addresses}';
    _connectedAddresses.add(addresses);
    widget.connector.knownHosts.hold(addresses, target.addresses);
  }

  Future<SSHClient> _connect(ConnectionTarget target, {void Function(SSHClient client)? onClient}) {
    _keepKnowing(target);
    SSHClient? latest;
    Future<T> question<T>(T declined, Future<T> Function() ask) async {
      await widget.vault.whenUnlocked();
      bool ended() => !mounted || (latest?.isClosed ?? false);
      if (ended()) return declined;
      final answer = await ask();
      return ended() ? declined : answer;
    }

    return widget.connector.connect(
      target,
      onClient: (client) {
        latest = client;
        onClient?.call(client);
      },
      promptHostKey: ({required target, required presented, required status, previous}) async =>
          status == HostKeyStatus.changed && !widget.vault.isUnlocked
          ? false
          : question(
              false,
              () => _askHostKey(target: target, presented: presented, status: status, previous: previous),
            ),
      askLogin: ({required target, required name, required instruction, required prompts}) =>
          question(null, () => _askLogin(target: target, name: name, instruction: instruction, prompts: prompts)),
    );
  }

  Future<SSHClient> _connectFor(BuildContext context, HostEntry host) async {
    final target = await _targetOf(host, protocol: ConnectionProtocol.ssh, startup: StartupSnippet.none);
    if (target == null) throw const ForwardException(ForwardProblem.connectFailed);
    return _connect(target);
  }

  RuleConnect _connectRule(BuildContext context, HostEntry host) {
    ConnectionTarget? target;
    return ({required attended}) async {
      final signIn = target ??= mounted
          ? await _targetOf(host, protocol: ConnectionProtocol.ssh, startup: StartupSnippet.none)
          : null;
      if (signIn == null) throw const ForwardCancelled();
      if (attended) return _connect(signIn);
      _keepKnowing(signIn);
      return widget.connector.connect(
        signIn,
        askUser: false,
        promptHostKey: ({required target, required presented, required status, previous}) async => false,
      );
    };
  }

  Future<void> _startForwards() async {
    await widget.vault.whenUnlocked();
    if (!mounted) return;
    for (final rule in widget.vault.forwards.where((rule) => rule.autoStart)) {
      final host = widget.vault.entry<HostEntry>(rule.hostId);
      if (host == null || !host.isSsh) continue;
      await _forwards.start(rule, _connectRule(context, host), keepTrying: true);
      if (!mounted) return;
    }
  }

  Future<bool> _keyOpens(BuildContext context, HostEntry host) async {
    final target = await _targetOf(host, protocol: ConnectionProtocol.ssh, startup: StartupSnippet.none);
    return target != null && await widget.connector.acceptsKey(target, promptHostKey: _askHostKey);
  }

  Future<ConnectionTarget?> _targetOf(
    HostEntry host, {
    ConnectionProtocol? protocol,
    StartupSnippet startup = StartupSnippet.askForValues,
  }) => connectionTargetFor(context, widget.vault, host, protocol: protocol, startup: startup);

  Future<void> _connectHost(HostEntry host) async {
    final target = await _targetOf(host);
    if (target != null && mounted) unawaited(_open(target));
  }

  Future<void> _open(ConnectionTarget target, {String? runOnce, SessionTab? after}) async {
    final host = widget.vault.entry<HostEntry>(target.hostId);
    final options = TerminalOptions.of(_prefs);
    final session = TerminalSession(target, scrollback: options.scrollback)
      ..vault = widget.vault
      ..runOnce = runOnce
      ..autocomplete = _prefs.autocomplete ?? true
      ..autoReconnect = options.autoReconnect
      ..markText = _markText
      ..hostName = host?.name
      ..os = host?.os
      ..tint = host?.tint;
    if (host != null) session.onCommand = (command) => _commands.add(host.id, command);
    if (host != null && host.os == null && host.isSsh) {
      session.onOsDetected = (os) {
        final latest = widget.vault.entry<HostEntry>(host.id);
        if (latest == null || latest.os != null) return;
        final detected = HostEntry.fromJson(latest.id, {...latest.dataJson(), 'os': os.name});
        widget.vault.putAll(const [], refreshed: [detected]).ignore();
      };
    }
    final tab = TerminalTab(session);
    _add(tab, after: after);
    if (target.protocol != ConnectionProtocol.local) recordHistory(widget.vault, session);
    if (widget.settings.value.sessionLogs) {
      final log = await _startLog(target);
      if (!mounted || !_tabs.contains(tab)) return unawaited(log?.close());
      session.log = log;
      _stopLogsWhenOff();
    }
    unawaited(session.start(widget.connector, _askHostKey));
  }

  void _stopLogsWhenOff() {
    if (widget.settings.value.sessionLogs) return;
    for (final TerminalTab(:session) in _terminals) {
      session.log?.close().ignore();
      session.log = null;
    }
  }

  Future<SessionLog?> _startLog(ConnectionTarget target) async {
    final now = DateTime.now();
    widget.logs.deleteOlderThan(widget.settings.value.sessionLogDays, now).ignore();
    try {
      return await widget.logs.start(target.label, now);
    } catch (_) {
      return null;
    }
  }

  void _openLogsOf(HostEntry host) =>
      openLogs(context, logs: widget.logs, vault: widget.vault, settings: widget.settings, host: host);

  String _markText(SessionMark mark) {
    if (!mounted) return '';
    final t = AppLocalizations.of(context);
    final text = switch (mark) {
      SessionMark.dropped => t.sessionDropped,
      SessionMark.reconnected => t.sessionReconnected,
    };
    return timedMark(DateFormat.Hm().format(DateTime.now()), text, Directionality.of(context));
  }

  Future<ConnectionTarget?> _freshTarget(TerminalTab tab) async {
    final target = await _savedTarget(tab.session);
    return tab.withoutMosh ? target?.withoutMosh() : target;
  }

  Future<ConnectionTarget?> _savedTarget(TerminalSession session) async {
    final host = widget.vault.entry<HostEntry>(session.target.hostId);
    if (host == null) {
      return canSignInAgain(session) ? _signInAgain(session) : session.target;
    }
    final fresh = await _targetOf(host, protocol: session.target.protocol, startup: StartupSnippet.onlyWithoutValues);
    return fresh != null && fresh.protocol == ConnectionProtocol.ssh && startupAsksForValues(widget.vault, host)
        ? fresh.withStartupCommand(session.target.startupCommand)
        : fresh;
  }

  Future<ConnectionTarget?> _signInAgain(TerminalSession session) =>
      signInAgain(context, widget.vault, session.target, problem: session.problem!, via: session.problemVia);

  Future<void> _reconnect(SessionTab tab) async {
    switch (tab) {
      case FilesTab():
        tab.reconnect();
      case TerminalTab():
        await _reconnectTo(tab, _freshTarget(tab));
    }
  }

  Future<void> _reconnectTo(TerminalTab tab, Future<ConnectionTarget?> next) async {
    tab.session.cancelReconnect();
    final target = await next;
    if (target != null && _tabs.contains(tab)) await tab.session.reconnect(target);
  }

  Future<void> _editFailedHost(TerminalTab tab) async {
    if (await editFailedHost(context, widget.vault, tab.session) && mounted) await _reconnect(tab);
  }

  Future<void> _duplicate(TerminalTab tab) async {
    final session = tab.session;
    final target = session.wasConnected ? session.target : await _freshTarget(tab);
    if (target != null && mounted) await _open(target, after: _tabs.contains(tab) ? tab : null);
  }

  late final _places = ServerPlaces(
    vault: widget.vault,
    connect: _connectFiles,
    autoReconnect: _reconnectsFiles,
    open: () => [
      for (final session in {
        for (final TerminalTab(:session) in _terminals)
          if (session.isSsh && session.state == SessionState.connected) session.target.label: session,
      }.values)
        (label: session.target.label, files: () => _browserOf(session)),
    ],
  );

  bool _reconnectsFiles() => TerminalOptions.of(_prefs).autoReconnect;

  OpenConnection _connectFiles(HostEntry host) => _keptOnItsServer(
    ({required asks}) => !mounted
        ? Future.value()
        : connectionTargetFor(
            context,
            widget.vault,
            widget.vault.entry<HostEntry>(host.id) ?? host,
            protocol: ConnectionProtocol.ssh,
            startup: StartupSnippet.none,
            asks: asks,
          ),
  );

  OpenConnection _keptOnItsServer(
    Future<ConnectionTarget?> Function({required bool asks}) latest, {
    ConnectionTarget? opened,
  }) {
    var lastTried = opened;
    ConnectException? refusal;
    ConnectionTarget? refusedAsSaved;
    bool wasRefused(ConnectionTarget saved) => switch (refusedAsSaved) {
      final refused? => saved.reachesSameServer(refused) && saved.signsInLike(refused),
      null => false,
    };
    bool isOfThisServer(ConnectionTarget saved) => opened == null || saved.reachesSameServer(opened!);
    return (opening, {required attended}) async {
      final saved = await latest(asks: false);
      final mustAsk = saved == null && opened == null;
      final fromHost = mustAsk
          ? await latest(asks: true)
          : saved != null && isOfThisServer(saved) && !wasRefused(saved)
          ? saved
          : null;
      final target = fromHost != null || mustAsk
          ? fromHost
          : refusal != null && attended && mounted && widget.vault.isUnlocked
          ? await signInAgain(
              context,
              widget.vault,
              lastTried!,
              problem: refusal!.problem,
              via: refusal!.via,
              sameUser: opened != null,
            )
          : lastTried;
      if (target == null) throw const FileProblemException(FileProblem.disconnected);
      lastTried = target;
      refusal = null;
      try {
        final client = await _connect(target, onClient: opening);
        opened = target;
        return client;
      } on ConnectException catch (e) {
        if (signInProblems.contains(e.problem) && target.hop(e.via) != null) {
          refusal = e;
          if (target == fromHost) refusedAsSaved = target;
        }
        rethrow;
      }
    };
  }

  static ConnectionTarget _onTheServerOf(ConnectionTarget opened, ConnectionTarget latest) =>
      latest.reachesSameServer(opened) ? latest : opened;

  Future<SftpClient?> _sftpOf(TerminalSession session, ConnectionTarget opened) async {
    if (session.target.mosh) return null;
    await session.reconnected();
    final client = session.target.reachesSameServer(opened) ? session.client : null;
    return client == null ? null : await openSftpOn(client);
  }

  FileBrowser _browserOf(TerminalSession session) {
    final opened = session.target;
    return filesOver(
      _keptOnItsServer(({required asks}) async => session.target, opened: opened),
      shared: () => _sftpOf(session, opened),
      autoReconnect: _reconnectsFiles,
    );
  }

  FilesTab _filesOf(TerminalSession session) {
    final opened = session.target;
    return FilesTab(
      _browserOf(session),
      address: opened.label,
      hostName: session.hostName,
      origin: (session: session, target: opened),
      terminalTarget: () async => _onTheServerOf(opened, session.target),
    );
  }

  void _openFilesOf(TerminalSession session) {
    final shown = _tabs.whereType<FilesTab>().where((tab) => tab.isOver(session) && tab.open).firstOrNull;
    shown == null ? _add(_filesOf(session)) : _select(shown);
  }

  void _openHostFiles(HostEntry host) {
    final side = _places.filesOf(host);
    _add(FilesTab(side.browser, address: side.title, hostName: host.name, terminalTarget: () => _targetOf(host)));
  }

  Future<void> _openTerminalOf(FilesTab files) async {
    final origin = _terminals.where((tab) => files.isOver(tab.session)).firstOrNull;
    if (origin != null) return _select(origin);
    final target = await files.terminalTarget();
    if (target != null && mounted) await _open(target, after: _tabs.contains(files) ? files : null);
  }

  Future<void> _runSnippet(TerminalSession session) async {
    final choice = await showSnippetPicker(context, widget.vault);
    if (choice != null && mounted) await _useSnippet(session, choice);
  }

  Future<void> _useSnippet(TerminalSession session, SnippetChoice choice) async {
    switch (choice) {
      case RunHere(:final snippet):
        final command = await snippetCommandToRun(context, snippet);
        if (command != null) session.run(command);
      case PasteHere(:final snippet):
        final filled = await snippetCommandToRun(context, snippet, action: AppLocalizations.of(context).paste);
        final command = filled?.trimRight();
        if (command != null && mounted && await confirmSnippetLines(context, session, command)) session.paste(command);
      case RunOnHosts(:final snippet, :final hosts):
        return _runOnHosts(snippet, hosts);
    }
    session.panel?.focus();
  }

  Future<void> _showCommands(TerminalSession session) =>
      showCommandHistory(context, widget.vault, session, store: _commands);

  void _showAppearance(TerminalSession session) => isDesktopLayout(context)
      ? setState(() => _side = SidePanelView.appearance)
      : showTerminalAppearance(context, widget.vault, session, onKeyBar: widget.showKeyBar ? _editKeyBar : null);

  Future<void> _editKeyBar() async {
    final draft = SettingsDraft(widget.vault, widget.settings);
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => KeyBarEditorPage(draft: draft)));
    draft.dispose();
  }

  Future<void> _runOnHosts(SnippetEntry snippet, List<HostEntry> hosts) async {
    final command = await snippetCommandToRun(context, snippet);
    if (command == null) return;
    final before = {..._tabs};
    for (final host in hosts) {
      if (!mounted) return;
      final target = await _targetOf(host, protocol: ConnectionProtocol.ssh, startup: StartupSnippet.onlyWithoutValues);
      if (target != null && mounted) unawaited(_open(target, runOnce: command));
    }
    final opened = _terminals.where((tab) => !before.contains(tab)).take(_maxPanes).toList();
    if (!mounted || opened.isEmpty) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
    if (opened.length < 2 || !isDesktopLayout(context)) return;
    _splitOnly(opened);
  }

  void _splitOnly(List<TerminalTab> panes) => setState(() {
    _split
      ..clear()
      ..addAll(panes);
    _grid = true;
    _current = panes.first;
  });

  Future<void> _dropped(TerminalSession session, List<String> paths) async {
    if (paths.isEmpty || session.state != SessionState.connected) return;
    if (session.target.protocol == ConnectionProtocol.local) {
      session.paste(droppedPathsInput(paths));
      return;
    }
    if (!session.isSsh) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(AppLocalizations.of(context).dropNeedsSsh)));
      return;
    }
    final tab = _filesOf(session);
    await tab.browser.start();
    if (!mounted) return tab.dispose();
    _add(tab);
    final folder = tab.browser.path;
    if (folder == null) return;
    final dropped = await localChoice(paths);
    TransferCenter.instance.copy(
      dropped.entries,
      from: dropped.store,
      to: tab.browser.store,
      folder: folder,
      toLabel: tab.address,
    );
  }

  List<TerminalTab> get _savedHostTabs => [
    for (final tab in _terminals)
      if (tab.session.target.hostId != null) tab,
  ];

  Future<void> _saveWorkspace() async {
    if (_savedHostTabs.isEmpty) return;
    final name = await askWorkspaceName(context);
    if (name == null || !mounted) return;
    final tabs = _savedHostTabs;
    await widget.vault.put(
      WorkspaceEntry(
        id: widget.vault.newId(),
        name: name,
        hostIds: [for (final tab in tabs) tab.session.target.hostId!],
        tabNames: [for (final tab in tabs) tab.session.title],
        splitTabs: [
          if (_grid)
            for (final tab in _panes)
              if (tabs.contains(tab)) tabs.indexOf(tab as TerminalTab),
        ],
      ),
    );
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(AppLocalizations.of(context).workspaceSaved(name, tabs.length))));
  }

  Future<void> _openWorkspace(WorkspaceEntry workspace) async {
    final opened = <int, TerminalTab>{};
    for (final (i, id) in workspace.hostIds.indexed) {
      final host = widget.vault.entry<HostEntry>(id);
      if (host == null || !mounted) continue;
      final before = {..._tabs};
      await _connectHost(host);
      final tab = _terminals.where((tab) => !before.contains(tab)).firstOrNull;
      if (tab == null) continue;
      tab.session.rename(workspace.tabNames.elementAtOrNull(i));
      opened[i] = tab;
    }
    final panes = [for (final i in workspace.splitTabs.take(_maxPanes)) ?opened[i]];
    if (mounted && panes.length > 1) _splitOnly(panes);
  }

  Future<void> _rename(TerminalTab tab) async {
    final name = await askTabName(context, tab.session.title ?? '');
    if (name != null && _tabs.contains(tab)) tab.session.rename(name);
  }

  void _openPalette() {
    final t = AppLocalizations.of(context);
    showCommandPalette(context, [
      for (final tab in _tabs)
        PaletteItem(
          icon: tab is FilesTab ? Icons.folder_outlined : Icons.terminal_rounded,
          title: tab.title,
          kind: t.paletteOpenTab,
          run: () => _select(tab),
        ),
      for (final host in widget.vault.hosts)
        PaletteItem(
          icon: Icons.dns_outlined,
          title: host.name,
          detail: host.label,
          kind: t.paletteConnect,
          run: () => _connectHost(host),
        ),
      if (isDesktopLayout(context))
        for (final (section, icon, label) in [
          (DeskSection.hosts, Icons.dns_outlined, t.hostsTitle),
          (DeskSection.keys, Icons.key_outlined, t.keysTitle),
          (DeskSection.identities, Icons.badge_outlined, t.identitiesTitle),
          (DeskSection.knownHosts, Icons.verified_user_outlined, t.knownHostsTitle),
          (DeskSection.forwards, Icons.swap_horiz_rounded, t.forwardsTitle),
          (DeskSection.snippets, Icons.code_rounded, t.snippetsTitle),
          (DeskSection.history, Icons.history_rounded, t.historyTitle),
          (DeskSection.settings, Icons.settings_outlined, t.settingsTitle),
        ])
          PaletteItem(icon: icon, title: label, kind: t.paletteSection, run: () => _showSection(section)),
      for (final workspace in widget.vault.workspaces)
        PaletteItem(
          icon: Icons.dashboard_outlined,
          title: workspace.name,
          kind: t.paletteWorkspace,
          run: () => _openWorkspace(workspace),
        ),
      PaletteItem(icon: Icons.lock_outline, title: t.lockNow, kind: t.paletteAction, run: widget.vault.lock),
      PaletteItem(
        icon: Icons.keyboard_outlined,
        title: t.keyboardShortcuts,
        kind: t.paletteAction,
        run: () => showShortcuts(context),
      ),
    ], quick: (query) => quickConnectItem(t, query, (target) => _connectHost(quickHost(widget.vault, target))));
  }

  List<_TabAction> _tabActions(SessionTab tab) => [
    if (tab is TerminalTab) ...[
      _TabAction.rename,
      if (tab.session.target.protocol != ConnectionProtocol.serial) _TabAction.duplicate,
    ],
    _TabAction.reconnect,
    if (tab is TerminalTab && tab.session.isSsh && tab.state == SessionState.connected) _TabAction.files,
    if (tab is FilesTab) _TabAction.terminal,
    _TabAction.close,
    if (_tabs.length > 1) _TabAction.closeOthers,
    if (_savedHostTabs.isNotEmpty) _TabAction.saveWorkspace,
  ];

  (String, IconData, String) _describe(AppLocalizations t, _TabAction action) => switch (action) {
    _TabAction.rename => ('tabRename', Icons.edit_outlined, t.renameTab),
    _TabAction.duplicate => ('tabDuplicate', Icons.control_point_duplicate_rounded, t.duplicateAction),
    _TabAction.reconnect => ('tabReconnect', Icons.refresh_rounded, t.reconnect),
    _TabAction.files => ('tabFiles', Icons.folder_open_rounded, t.openFiles),
    _TabAction.terminal => ('tabTerminal', Icons.terminal_rounded, t.openTerminal),
    _TabAction.find => ('sessionFind', Icons.search_rounded, t.searchTerminal),
    _TabAction.clear => ('sessionClear', Icons.cleaning_services_outlined, t.clearTerminal),
    _TabAction.appearance => ('sessionAppearance', Icons.palette_outlined, t.terminalSettingsTitle),
    _TabAction.commands => ('openCommands', Icons.history_rounded, t.commandsTitle),
    _TabAction.broadcast => ('broadcast', Icons.cell_tower_outlined, t.broadcastInput),
    _TabAction.newConnection => ('sessionNew', Icons.add_rounded, t.newConnection),
    _TabAction.close => ('tabClose', Icons.close_rounded, t.closeSession),
    _TabAction.closeOthers => ('tabCloseOthers', Icons.clear_all_rounded, t.closeOtherTabs),
    _TabAction.saveWorkspace => ('tabSaveWorkspace', Icons.dashboard_outlined, t.saveWorkspace),
  };

  List<PopupMenuEntry<_TabAction>> _menuOf(BuildContext context, List<_TabAction> actions) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return [
      for (final action in actions)
        if (_describe(t, action) case (final key, final icon, final label))
          PopupMenuItem(
            key: ValueKey(key),
            value: action,
            child: Row(
              children: [
                Icon(icon, size: 20, color: action == _TabAction.broadcast && _broadcast ? c.danger : c.muted),
                const SizedBox(width: 14),
                Flexible(child: Text(label)),
              ],
            ),
          ),
    ];
  }

  Future<void> _tabMenu(SessionTab tab, Offset at) async {
    final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
    final action = await showMenu<_TabAction>(
      context: context,
      position: RelativeRect.fromRect(at & const Size(1, 1), Offset.zero & overlay.size),
      items: _menuOf(context, _tabActions(tab)),
    );
    if (action != null && mounted) await _act(action, tab);
  }

  Future<void> _act(_TabAction action, SessionTab tab) async {
    switch (action) {
      case _TabAction.rename:
        await _rename(tab as TerminalTab);
      case _TabAction.duplicate:
        await _duplicate(tab as TerminalTab);
      case _TabAction.reconnect:
        await _reconnect(tab);
      case _TabAction.files:
        _openFilesOf((tab as TerminalTab).session);
      case _TabAction.terminal:
        await _openTerminalOf(tab as FilesTab);
      case _TabAction.find:
        (tab as TerminalTab).session.panel?.find();
      case _TabAction.clear:
        (tab as TerminalTab).session.panel?.clear();
      case _TabAction.appearance:
        _showAppearance((tab as TerminalTab).session);
      case _TabAction.commands:
        await _showCommands((tab as TerminalTab).session);
      case _TabAction.broadcast:
        setState(() => _broadcast = !_broadcast);
      case _TabAction.newConnection:
        _newConnection();
      case _TabAction.close:
        await _close([tab]);
      case _TabAction.closeOthers:
        await _close([..._tabs]..remove(tab));
      case _TabAction.saveWorkspace:
        await _saveWorkspace();
    }
  }

  List<SessionTab> get _panes => [
    for (final tab in _split)
      if (_tabs.contains(tab)) tab,
  ];

  bool get _splitShown => _grid && _panes.length > 1 && _panes.contains(_current);

  bool get _splitFits => MediaQuery.sizeOf(context).width >= _splitMinWidth && isDesktopLayout(context);

  List<SessionTab> get _visible => !widget.vault.isUnlocked
      ? const []
      : _splitShown && _splitFits
      ? _panes
      : [?_current];

  void _toggleSplit() => setState(() {
    if (_splitShown) {
      _grid = false;
      return;
    }
    final current = _current;
    if (current == null) return;
    if (!_split.contains(current) && _split.length < _maxPanes) _split.add(current);
    if (_panes.length < 2) {
      final newest = _terminals.where((tab) => !_split.contains(tab)).lastOrNull;
      if (newest != null) _split.add(newest);
    }
    _grid = true;
  });

  void _placeInSplit(SessionTab dragged, SessionTab target, {required bool after}) {
    if (dragged == target) return;
    setState(() {
      if (!_split.contains(target)) _split.add(target);
      final moving = _split.remove(dragged);
      if (!moving && _split.length >= _maxPanes) return;
      _split.insert(_split.indexOf(target) + (after ? 1 : 0), dragged);
      _grid = true;
      _current = dragged;
    });
  }

  void _removeFromSplit(SessionTab tab) => setState(() {
    _split.remove(tab);
    if (_panes.length < 2) {
      _grid = false;
    } else if (tab == _current) {
      _current = _panes.first;
    }
  });

  Widget _dropHalves(SessionTab target) {
    final c = context.colors;
    Widget half({required bool after}) => Expanded(
      child: DragTarget<SessionTab>(
        onWillAcceptWithDetails: (drag) => drag.data != target && drag.data is TerminalTab,
        onAcceptWithDetails: (drag) => _placeInSplit(drag.data, target, after: after),
        builder: (context, offered, _) => IgnorePointer(
          child: ColoredBox(
            key: ValueKey('drop-${after ? 'after' : 'before'}-${_tabs.indexOf(target)}'),
            color: offered.isEmpty ? Colors.transparent : c.brand.withValues(alpha: 0.22),
          ),
        ),
      ),
    );
    return Positioned.fill(
      child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [half(after: false), half(after: true)]),
    );
  }

  Widget _pane(SessionTab tab) {
    final c = context.colors;
    final active = tab == _current;
    return Listener(
      onPointerDown: active ? null : (_) => _select(tab),
      child: Container(
        key: ValueKey('pane-${_tabs.indexOf(tab)}'),
        foregroundDecoration: BoxDecoration(
          border: Border.all(color: active ? c.brand : c.line, width: active ? 2 : 1),
        ),
        child: Stack(
          children: [
            Positioned.fill(child: _panel(tab, inPane: true)),
            _dropHalves(tab),
          ],
        ),
      ),
    );
  }

  Widget _paneControls(SessionTab tab) {
    final c = context.colors;
    final t = AppLocalizations.of(context);
    final i = _tabs.indexOf(tab);
    Widget button(IconData icon) => SizedBox(
      width: 30,
      height: double.infinity,
      child: Icon(icon, size: 17, color: c.muted),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Draggable<SessionTab>(
          key: ValueKey('paneHandle-$i'),
          data: tab,
          feedback: DraggedTab(tab: tab),
          child: Tooltip(
            message: t.movePane,
            child: MouseRegion(cursor: SystemMouseCursors.grab, child: button(Icons.drag_indicator_rounded)),
          ),
        ),
        Tooltip(
          message: t.removeFromSplit,
          child: InkWell(
            key: ValueKey('paneRemove-$i'),
            canRequestFocus: false,
            borderRadius: BorderRadius.circular(6),
            onTap: () => _removeFromSplit(tab),
            child: button(Icons.close_fullscreen_rounded),
          ),
        ),
      ],
    );
  }

  Widget _panel(SessionTab tab, {bool inPane = false}) => KeyedSubtree(
    key: tab.panelKey,
    child: KeepSize(
      shown: tab is FilesTab || _visible.contains(tab),
      child: switch (tab) {
        FilesTab() => _filesPanel(tab),
        TerminalTab() => _terminalPanel(tab, inPane: inPane),
      },
    ),
  );

  Widget _filesPanel(FilesTab tab) => Theme(
    data: Theme.of(
      context,
    ).copyWith(appBarTheme: Theme.of(context).appBarTheme.copyWith(toolbarHeight: sessionBarHeight)),
    child: FilesPage(
      key: tab.page,
      browser: tab.browser,
      title: tab.address,
      settings: widget.settings,
      places: _places,
    ),
  );

  Widget _terminalPanel(TerminalTab tab, {required bool inPane}) {
    final session = tab.session;
    final panel = Focus(
      focusNode: tab.area,
      canRequestFocus: false,
      skipTraversal: true,
      child: TerminalPanel(
        session: session,
        focusNode: tab.focus,
        showKeyBar: widget.showKeyBar,
        showStatusLine: !widget.showKeyBar || isDesktopLayout(context),
        notice: SaveOffer(vault: widget.vault, session: session),
        onReconnect: () => _reconnect(tab),
        onSignInAgain: () => _reconnectTo(tab, _signInAgain(session)),
        onEditHost: failedHostOf(widget.vault, session) == null ? null : () => _editFailedHost(tab),
        onPlainSsh: () {
          tab.withoutMosh = true;
          _reconnect(tab);
        },
        theme: sessionTheme(widget.vault, session).theme,
        fontSize: _prefs.fontSize ?? defaultFontSize,
        snippets: _snippets,
        identities: widget.vault.identities,
        options: TerminalOptions.of(_prefs),
        paneControls: inPane ? _paneControls(tab) : null,
        isAppShortcut: (event) => _shortcutFor(event) != null,
        onSnippets: () => _runSnippet(session),
        onHistory: () => _showCommands(session),
        onAppearance: () => _showAppearance(session),
      ),
    );
    if (!_dropSupported) return panel;
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return DropTarget(
      enable: _visible.contains(tab),
      onDragEntered: (_) => setState(() => _dragOver = tab),
      onDragExited: (_) => setState(() => _dragOver = null),
      onDragDone: (detail) {
        setState(() => _dragOver = null);
        _dropped(session, [for (final file in detail.files) file.path]);
      },
      child: Stack(
        children: [
          panel,
          if (_dragOver == tab)
            Positioned.fill(
              child: IgnorePointer(
                child: ColoredBox(
                  key: const ValueKey('dropHint'),
                  color: c.brand.withValues(alpha: 0.18),
                  child: Center(
                    child: Text(
                      session.target.protocol == ConnectionProtocol.local
                          ? t.dropPastePaths
                          : t.dropUploadTo(session.target.host),
                      style: TextStyle(color: c.brand, fontSize: 20, fontWeight: FontWeight.w800),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _content(Widget home) {
    final current = _current;
    final panes = _splitShown && _splitFits ? _panes : const <SessionTab>[];
    final columns = sqrt(panes.length).ceil();
    return Stack(
      children: [
        Positioned.fill(
          child: IndexedStack(
            sizing: StackFit.expand,
            index: panes.isNotEmpty
                ? null
                : current == null
                ? 0
                : _tabs.indexOf(current) + 1,
            children: [home, for (final tab in _tabs) panes.contains(tab) ? const SizedBox.shrink() : _panel(tab)],
          ),
        ),
        if (panes.isNotEmpty)
          Positioned.fill(
            child: ResizableGrid(
              rows: [
                for (var row = 0; row < panes.length; row += columns)
                  [for (final tab in panes.skip(row).take(columns)) _pane(tab)],
              ],
            ),
          )
        else if (current is TerminalTab && _splitFits)
          _dropHalves(current),
      ],
    );
  }

  void _settle(Duration _) {
    if (!mounted) return;
    final visible = _visible;
    for (final tab in _terminals) {
      tab.session.shown = visible.contains(tab);
    }
    scheduleMicrotask(_focusTerminal);
  }

  void _focusTerminal() {
    if (!mounted) return;
    final current = _current;
    final typingIn = _onTop && current is TerminalTab && _visible.contains(current) ? current : null;
    final arrived = typingIn != _typingIn;
    _typingIn = typingIn;
    if (typingIn == null || typingIn.area.hasFocus) return;
    final focused = FocusManager.instance.primaryFocus;
    if (arrived || focused == null || focused is FocusScopeNode) typingIn.focus.requestFocus();
  }

  Widget _desktopBar() {
    final current = _current;
    return Row(
      children: [
        Expanded(
          child: TabStrip(
            tabs: _tabs,
            current: current,
            inSplit: _split.toSet(),
            onSelect: _select,
            onClose: (tab) => _close([tab]),
            onRename: _rename,
            onMenu: _tabMenu,
            onMove: _move,
            onNew: _newConnection,
          ),
        ),
        if (current is TerminalTab)
          ListenableBuilder(listenable: current.changes, builder: (context, _) => _desktopActions(current)),
      ],
    );
  }

  Widget _desktopActions(TerminalTab tab) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final session = tab.session;
    final connected = tab.state == SessionState.connected;
    final terminals = _terminals.length;
    if (!connected && terminals < 2) return const SizedBox.shrink();
    final labelled = MediaQuery.sizeOf(context).width >= _labelledActionsMinWidth;
    Widget action(String key, IconData icon, String label, VoidCallback onPressed) => Padding(
      padding: const EdgeInsetsDirectional.only(start: 8),
      child: labelled
          ? OutlinedButton.icon(
              key: ValueKey(key),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                visualDensity: VisualDensity.compact,
              ),
              onPressed: onPressed,
              icon: Icon(icon, size: 18),
              label: Text(label),
            )
          : IconButton(
              key: ValueKey(key),
              tooltip: label,
              visualDensity: VisualDensity.compact,
              icon: Icon(icon, size: 20),
              onPressed: onPressed,
            ),
    );
    return Container(
      height: tabBarHeight,
      padding: const EdgeInsetsDirectional.only(end: 8),
      decoration: BoxDecoration(
        color: tabBarColor(c),
        border: Border(bottom: BorderSide(color: c.line)),
      ),
      child: Row(
        children: [
          if (terminals > 1 && _splitFits)
            IconButton(
              key: const ValueKey('splitView'),
              tooltip: _splitShown ? t.unsplitView : t.splitView,
              isSelected: _splitShown,
              icon: const Icon(Icons.vertical_split_outlined),
              selectedIcon: const Icon(Icons.vertical_split),
              onPressed: _toggleSplit,
            ),
          if (terminals > 1) ...[
            const SizedBox(width: 4),
            IconButton(
              key: const ValueKey('broadcast'),
              tooltip: t.broadcastInput,
              isSelected: _broadcast,
              icon: const Icon(Icons.cell_tower_outlined),
              selectedIcon: Icon(Icons.cell_tower, color: c.danger),
              onPressed: () => setState(() => _broadcast = !_broadcast),
            ),
          ],
          if (_broadcast)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 4),
              child: Text(
                t.broadcastOn(terminals),
                style: TextStyle(color: c.danger, fontWeight: FontWeight.w700, fontSize: 13),
              ),
            ),
          if (connected) ...[
            action('openSnippetPicker', Icons.code_rounded, t.snippetsTitle, () => _showSide(SidePanelView.snippets)),
            action('openCommands', Icons.history_rounded, t.commandsTitle, () => _showSide(SidePanelView.commands)),
            if (session.isSsh)
              action('openFiles', Icons.folder_open_rounded, t.filesTitle, () => _openFilesOf(session)),
          ],
        ],
      ),
    );
  }

  Widget _desktop() {
    final c = context.colors;
    final section = _section == DeskSection.connections ? DeskSection.hosts : _section;
    return Scaffold(
      body: Row(
        children: [
          DesktopSidebar(
            section: section,
            sectionShown: _current == null,
            onSection: _showSection,
            onLock: widget.vault.lock,
            onToggleLocale: widget.onToggleLocale,
            onToggleTheme: widget.onToggleTheme,
            onShortcuts: () => showShortcuts(context),
            otherLanguageName: _otherLanguageName(context),
          ),
          Expanded(
            child: ColoredBox(
              color: c.page,
              child: Column(
                children: [
                  if (_tabs.isNotEmpty) _desktopBar(),
                  Expanded(
                    key: const ValueKey('content'),
                    child: Row(
                      children: [
                        Expanded(
                          child: _content(
                            KeyedSubtree(
                              key: ValueKey(section),
                              child: deskSectionTheme(context, _sectionPage(section)),
                            ),
                          ),
                        ),
                        if ((_current, _side) case (TerminalTab(:final session), final view?))
                          TerminalSidePanel(
                            vault: widget.vault,
                            store: _commands,
                            session: session,
                            view: view,
                            onView: (view) => setState(() => _side = view),
                            onSnippet: (choice) => _useSnippet(session, choice),
                            onKeyBar: widget.showKeyBar ? _editKeyBar : null,
                            onClose: () => setState(() => _side = null),
                          ),
                      ],
                    ),
                  ),
                  if (_current is! FilesTab) TransferStrip(center: TransferCenter.instance),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionPage(DeskSection section) => switch (section) {
    DeskSection.hosts || DeskSection.connections => HostsPage(
      vault: widget.vault,
      onConnect: _open,
      desktop: isDesktopLayout(context),
      sections: isDesktopLayout(context) ? null : _vaultSections(),
      searchFocus: _hostSearch,
      onFiles: _openHostFiles,
      onLogs: _openLogsOf,
      onOpenWorkspace: _openWorkspace,
    ),
    DeskSection.keys => KeysPage(vault: widget.vault, connect: _connectFor, check: _keyOpens),
    DeskSection.identities => IdentitiesPage(vault: widget.vault),
    DeskSection.knownHosts => KnownHostsPage(vault: widget.vault),
    DeskSection.forwards => PortForwardsPage(vault: widget.vault, manager: _forwards, connect: _connectRule),
    DeskSection.snippets => SnippetsPage(vault: widget.vault, onRun: _runOnHosts),
    DeskSection.history => HistoryPage(
      vault: widget.vault,
      onReconnect: _connectHost,
      logs: widget.logs,
      settings: widget.settings,
    ),
    DeskSection.settings => _settingsPage(),
  };

  SettingsPage _settingsPage({SettingsCategory initial = SettingsCategory.general}) => SettingsPage(
    vault: widget.vault,
    settings: widget.settings,
    sync: widget.sync,
    initial: initial,
    biometrics: widget.biometrics,
    commands: _commands,
    logs: widget.logs,
    closing: (openWork: _openWork, close: _closeApp),
  );

  void _pushSection(DeskSection section) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => _sectionPage(section)));

  Widget _vaultSections() {
    final t = AppLocalizations.of(context);
    return VaultSections(
      sections: [
        for (final (key, section, icon, label) in [
          ('openKeys', DeskSection.keys, Icons.key_rounded, t.keysTitle),
          ('openIdentities', DeskSection.identities, Icons.badge_outlined, t.identitiesTitle),
          ('openSnippets', DeskSection.snippets, Icons.code_rounded, t.snippetsTitle),
          ('openKnownHosts', DeskSection.knownHosts, Icons.verified_user_outlined, t.knownHostsTitle),
          ('openForwards', DeskSection.forwards, Icons.swap_horiz_rounded, t.forwardsTitle),
          ('openHistory', DeskSection.history, Icons.history_rounded, t.historyTitle),
        ])
          (key: key, icon: icon, label: label, open: () => _pushSection(section)),
      ],
    );
  }

  static const _phonePlaces = [DeskSection.hosts, DeskSection.connections, DeskSection.settings];

  DeskSection get _phonePlace => _phonePlaces.contains(_section) ? _section : DeskSection.hosts;

  Widget _phone() {
    final current = _current;
    return Scaffold(
      body: Column(
        children: [
          if (current != null) _phoneBar(current),
          Expanded(
            key: const ValueKey('content'),
            child: MediaQuery.removePadding(
              context: context,
              removeTop: current != null,
              child: SafeArea(
                top: false,
                left: current != null,
                right: current != null,
                bottom: current != null,
                child: Column(
                  children: [
                    Expanded(child: _content(_phoneHome())),
                    if (current is! FilesTab) TransferStrip(center: TransferCenter.instance),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: current == null ? _phoneNavigation() : null,
    );
  }

  Widget _phoneHome() {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    AppBar bar(Widget title, [List<Widget>? actions]) =>
        AppBar(backgroundColor: c.desk, foregroundColor: c.deskInk, titleSpacing: 16, title: title, actions: actions);
    final hosts = Scaffold(
      appBar: bar(
        Row(
          children: [
            TildeckLogo(tile: c.deskBright, stroke: c.desk, size: 26),
            const SizedBox(width: 10),
            Text(t.appName, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 20)),
          ],
        ),
        [
          IconButton(
            key: const ValueKey('lockVault'),
            tooltip: t.lockNow,
            color: c.deskMuted,
            icon: const Icon(Icons.lock_outline),
            onPressed: widget.vault.lock,
          ),
          IconButton(
            key: const ValueKey('openSync'),
            tooltip: t.syncTitle,
            color: c.deskMuted,
            icon: const Icon(Icons.cloud_sync_outlined),
            onPressed: () =>
                Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => AccountPage(services: widget.sync))),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(child: _sectionPage(DeskSection.hosts)),
    );
    final place = _phonePlace;
    return IndexedStack(
      sizing: StackFit.expand,
      index: place == DeskSection.hosts ? 0 : 1,
      children: [
        hosts,
        switch (place) {
          DeskSection.connections => Scaffold(
            appBar: bar(Text(t.connectionsTitle, style: const TextStyle(fontWeight: FontWeight.w700))),
            body: ConnectionsPage(
              vault: widget.vault,
              tabs: [..._tabs],
              forwards: _forwards,
              transferring: () => _transferringBesides(_tabs),
              onSelect: _select,
              onClose: (tab) => _close([tab]),
              onNew: _newConnection,
              onOpenForwards: () => _pushSection(DeskSection.forwards),
            ),
          ),
          DeskSection.settings => _sectionPage(DeskSection.settings),
          _ => const SizedBox.shrink(),
        },
      ],
    );
  }

  Widget _phoneNavigation() {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: c.line)),
      ),
      child: NavigationBar(
        height: 64,
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        indicatorColor: c.brand.withValues(alpha: 0.18),
        selectedIndex: _phonePlaces.indexOf(_phonePlace),
        onDestinationSelected: (i) => _showSection(_phonePlaces[i]),
        destinations: [
          NavigationDestination(
            key: const ValueKey('placeHosts'),
            icon: const Icon(Icons.dns_outlined),
            selectedIcon: Icon(Icons.dns_rounded, color: c.brand),
            label: t.hostsTitle,
          ),
          NavigationDestination(
            key: const ValueKey('placeConnections'),
            icon: _connectionsBadge(const Icon(Icons.terminal_rounded)),
            selectedIcon: _connectionsBadge(Icon(Icons.terminal_rounded, color: c.brand)),
            label: t.connectionsTitle,
          ),
          NavigationDestination(
            key: const ValueKey('placeSettings'),
            icon: const Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings_rounded, color: c.brand),
            label: t.settingsTitle,
          ),
        ],
      ),
    );
  }

  Widget _connectionsBadge(Widget icon) => ListenableBuilder(
    listenable: Listenable.merge([_forwards, TransferCenter.instance, for (final tab in _tabs) tab.changes]),
    builder: (context, _) {
      final c = context.colors;
      final count = _tabs.length + _transferringBesides(_tabs).length + _forwards.running;
      final waiting = _tabs.any((tab) => tab.waitsForUser);
      return Badge(
        isLabelVisible: count > 0,
        backgroundColor: waiting ? c.danger : c.brand,
        textColor: waiting ? Colors.white : c.brandContrast,
        label: Text('$count'),
        child: icon,
      );
    },
  );

  Widget _phoneBar(SessionTab tab) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return SessionBar(
      tab: tab,
      count: _tabs.length,
      others: _tabs.where((other) => other != tab),
      onBack: () => _select(null),
      onSwitcher: () => showSessionSwitcher(
        context,
        changes: _tabCount,
        tabs: () => _tabs,
        current: () => _current,
        onSelect: _select,
        onClose: (tab) => _close([tab]),
        onNew: _newConnection,
      ),
      onSwipe: _swipe,
      actions: [
        if (_broadcast)
          IconButton(
            key: const ValueKey('broadcastOff'),
            tooltip: t.broadcastOn(_terminals.length),
            icon: Icon(Icons.cell_tower, color: c.danger),
            onPressed: () => setState(() => _broadcast = false),
          ),
        ListenableBuilder(
          listenable: tab.changes,
          builder: (context, _) => Row(mainAxisSize: MainAxisSize.min, children: _phoneActions(tab)),
        ),
      ],
    );
  }

  List<Widget> _phoneActions(SessionTab tab) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final connected = tab.state == SessionState.connected;
    return [
      if (tab is TerminalTab && connected) ...[
        IconButton(
          key: const ValueKey('openSnippetPicker'),
          tooltip: t.snippetsTitle,
          icon: const Icon(Icons.code_rounded),
          onPressed: () => _runSnippet(tab.session),
        ),
        if (tab.session.isSsh)
          IconButton(
            key: const ValueKey('openFiles'),
            tooltip: t.filesTitle,
            icon: const Icon(Icons.folder_open_rounded),
            onPressed: () => _openFilesOf(tab.session),
          ),
      ],
      if (tab is FilesTab)
        IconButton(
          key: const ValueKey('openTerminal'),
          tooltip: t.openTerminal,
          icon: const Icon(Icons.terminal_rounded),
          onPressed: () => _openTerminalOf(tab),
        ),
      PopupMenuButton<_TabAction>(
        key: const ValueKey('sessionMenu'),
        tooltip: t.moreActions,
        iconColor: c.deskMuted,
        position: PopupMenuPosition.under,
        onSelected: (action) => _act(action, tab),
        itemBuilder: (context) => _menuOf(context, [
          if (tab is TerminalTab && widget.showKeyBar) ...[_TabAction.find, _TabAction.clear, _TabAction.appearance],
          if (tab is TerminalTab && connected) _TabAction.commands,
          if (tab is TerminalTab && _terminals.length > 1) _TabAction.broadcast,
          _TabAction.newConnection,
          ..._tabActions(tab).where((action) => action != _TabAction.files && action != _TabAction.terminal),
        ]),
      ),
    ];
  }

  void _goBack() {
    final current = _current;
    if (current == null) return _showSection(DeskSection.hosts);
    if (current is FilesTab && (current.page.currentState?.stepsBack ?? false)) return;
    if (current is TerminalTab && _side != null && isDesktopLayout(context)) return setState(() => _side = null);
    _select(null);
  }

  @override
  Widget build(BuildContext context) {
    _wireBroadcast();
    _onTop = ModalRoute.isCurrentOf(context) ?? true;
    WidgetsBinding.instance.addPostFrameCallback(_settle);
    final atHome = _current == null && _section == DeskSection.hosts;
    return PopScope(
      canPop: atHome || !widget.vault.isUnlocked,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _goBack();
      },
      child: isDesktopLayout(context) ? _desktop() : _phone(),
    );
  }

  String _otherLanguageName(BuildContext context) {
    final other = Localizations.localeOf(context).languageCode == 'he' ? const Locale('en') : const Locale('he');
    return lookupAppLocalizations(other).nativeLanguageName;
  }
}
