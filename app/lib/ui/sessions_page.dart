import 'dart:async';
import 'dart:convert' show jsonEncode;
import 'dart:io';
import 'dart:math' show min;
import 'dart:ui' show AppExitResponse, AppExitType;

import 'package:dartssh2/dartssh2.dart' show SSHClient, SSHUserInfoPrompt, SftpClient;
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../database/server_databases.dart';
import '../files/document_store.dart';
import '../files/transfers.dart';
import '../l10n/app_localizations.dart';
import '../local/local_shell.dart';
import '../one_at_a_time.dart';
import '../platform/background_connections.dart';
import '../platform/clipboard_files.dart' show clipboardFilesSupported;
import '../platform/host_shortcuts.dart';
import '../settings/device_settings.dart';
import '../settings/forwards_at_start.dart';
import '../settings/shortcuts.dart';
import '../ssh/file_browser.dart';
import '../ssh/history_recorder.dart';
import '../ssh/known_hosts.dart';
import '../ssh/port_forwarding.dart';
import '../ssh/quick_target.dart';
import '../ssh/security_key_pair.dart';
import '../ssh/serial.dart' show serialSupported;
import '../ssh/server_link.dart';
import '../ssh/shared_connection.dart';
import '../ssh/shell_quote.dart' show goToFolder;
import '../ssh/signer.dart' show SignRequest, SignerException, signWithoutAsking;
import '../ssh/ssh_connector.dart';
import '../ssh/terminal_session.dart';
import '../terminal/pane_tree.dart';
import '../terminal/session_log.dart';
import '../terminal/session_logs.dart';
import '../terminal/session_marks.dart';
import '../terminal/terminal_options.dart';
import '../theme.dart';
import '../vault/biometric_unlock.dart';
import '../vault/command_store.dart';
import '../vault/host_settings.dart' show agentOf;
import '../vault/models.dart';
import '../vault/outside_text.dart';
import '../vault/vault.dart';
import '../vault/when_unlocked.dart';
import 'account_page.dart';
import 'action_menu.dart';
import 'app_commands.dart';
import 'arrival.dart';
import 'attach_files.dart';
import 'command_history.dart';
import 'command_palette.dart';
import 'connect_host.dart';
import 'connections_page.dart';
import 'databases_page.dart';
import 'desktop_sidebar.dart';
import 'edit_failed_host.dart';
import 'file_dialogs.dart';
import 'file_texts.dart' show ltr;
import 'files_page.dart';
import 'history_page.dart';
import 'host_key_dialog.dart';
import 'hosts_page.dart';
import 'identities_page.dart';
import 'key_bar_editor.dart';
import 'keys_page.dart';
import 'keep_size.dart';
import 'large_title_bar.dart';
import 'known_hosts_page.dart';
import 'local_shells.dart' show localShellName;
import 'login_prompt_dialog.dart';
import 'log_tabs.dart';
import 'logs_page.dart';
import 'pane_frame.dart';
import 'pane_grid.dart';
import 'paste_dialog.dart';
import 'port_forwards_page.dart';
import 'quick_connect.dart';
import 'save_after_connecting.dart';
import 'security_key_dialog.dart';
import 'server_picker.dart';
import '../ssh/containers.dart';
import 'server_usage_view.dart';
import 'session_bar.dart';
import 'session_dialogs.dart';
import 'session_tab.dart';
import 'settings_page.dart';
import 'share_target.dart';
import 'sign_in_form.dart';
import 'snippets_page.dart';
import 'status_bar_style.dart';
import 'sync_status.dart';
import 'tab_strip.dart';
import 'team_notices.dart' show EndedAccessNotice, TeamAttentionLine;
import 'team_page.dart';
import 'terminal_appearance.dart';
import 'terminal_colors.dart';
import 'terminal_chooser.dart';
import 'terminal_panel.dart';
import 'terminal_side_panel.dart';
import 'transfers_view.dart';
import 'update_dialog.dart';
import 'vault_switcher.dart' show vaultNameOf;
import 'window_frame.dart';
import 'workspace_chip.dart' show renameWorkspace;

typedef _Place = ({String? folder, String? command});
typedef _FilesServer = ({String label, String? agentId});
typedef _SavedTab = ({String id, String? name, _Place place});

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

  final PersonalVault vault;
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
  addHost,
  reconnect,
  files,
  databases,
  terminal,
  logs,
  find,
  clear,
  appearance,
  commands,
  usage,
  broadcast,
  newConnection,
  takeOut,
  layout,
  close,
  closeOthers,
  saveChanges,
  saveAsNew,
  saveTabs,
}

class _SessionsPageState extends State<SessionsPage> {
  static const _labelledActionsMinWidth = 948.0;
  static const _everyActionMinWidth = 800.0;
  static const _narrowestTerminal = 400.0;
  static const _narrowestTabsInTitleBar = 440.0;
  static final _dropSupported = Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  final _strip = <StripTab>[];
  final _tabCount = ValueNotifier(0);
  final _connectedHosts = ValueNotifier(const <String>{});
  SessionTab? _current;
  final _lastUsed = <SessionTab>[];
  DeskSection _section = DeskSection.hosts;

  Set<TerminalTab> _broadcast = const {};
  TerminalTab? _dragOver;
  SidePanelView? _side;
  double? _draggedSideWidth;

  final _forwards = ForwardManager();
  final _questions = OneAtATime();
  var _disconnects = 0;
  final _connectedAddresses = <String>{};
  late final _commands = CommandStore(widget.vault);
  final _background = BackgroundConnections();
  late final AppLifecycleListener _lifecycle;

  PreferencesEntry _prefs = const PreferencesEntry();
  final _settingsPage = GlobalKey<SettingsPageState>();
  bool _onTop = true;
  bool _confirming = false;
  bool _reporting = false;
  var _shares = Future<void>.value();
  TerminalTab? _typingIn;

  List<SessionTab> get _tabs => [for (final tab in _strip) ..._sessionsIn(tab)];

  Iterable<TerminalTab> get _terminals => _tabs.whereType<TerminalTab>();

  Iterable<WorkspaceTab> get _workspaces => _strip.whereType<WorkspaceTab>();

  static List<SessionTab> _sessionsIn(StripTab tab) => switch (tab) {
    WorkspaceTab(:final panes) => panes,
    SessionTab() => [tab],
  };

  static SessionTab _shownIn(StripTab tab) => switch (tab) {
    WorkspaceTab(:final active) => active,
    SessionTab() => tab,
  };

  WorkspaceTab? _workspaceOf(SessionTab? tab) =>
      _workspaces.where((workspace) => workspace.panes.contains(tab)).firstOrNull;

  StripTab? _placeOf(SessionTab? tab) => _workspaceOf(tab) ?? tab;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    _lifecycle = AppLifecycleListener(
      onHide: () => _commands.save().ignore(),
      onExitRequested: _exitRequested,
      onStateChange: (_) => _reportConnections(),
      onResume: _openFromShortcut,
    );
    widget.vault.addListener(_vaultChanged);
    widget.settings.addListener(_settingsChanged);
    _forwards.addListener(_forwardsChanged);
    TransferCenter.instance.addListener(_reportConnections);
    _background.listen(onDisconnectAll: _disconnectAll, onOpen: _openFromNotification);
    widget.connector
      ..askLogin = _askLogin
      ..useSecurityKey = _useSecurityKey
      ..keepAlive = _keepAlive
      ..postQuantum = () => _prefs.postQuantum ?? true;
    _readVault();
    WidgetsBinding.instance.addPostFrameCallback((_) => _startForwards());
    WidgetsBinding.instance.addPostFrameCallback((_) => _deleteDatabasesOfDeletedHosts());
    widget.openedLink.addListener(_fillFromLink);
    WidgetsBinding.instance.addPostFrameCallback((_) => _fillFromLink());
    widget.wantsUpdate.addListener(_showUpdate);
    widget.settings.addListener(_stopLogsWhenOff);
    WidgetsBinding.instance.addPostFrameCallback((_) => _showUpdate());
    WidgetsBinding.instance.addPostFrameCallback((_) => _openFromShortcut());
    if (sharingSupported) {
      DocumentStore.onShared = _takeSharesInTurn;
      WidgetsBinding.instance.addPostFrameCallback((_) => _takeSharesInTurn());
    }
  }

  Future<void> _showUpdate() async {
    if (!widget.wantsUpdate.value) return;
    await widget.vault.whenUnlocked();
    if (!mounted || !widget.wantsUpdate.value) return;
    widget.wantsUpdate.value = false;
    _showSettings(SettingsCategory.about);
  }

  void _takeSharesInTurn() => _shares = _shares.whenComplete(_takeShares);

  Future<void> _whenVaultsOpen() async => switch (widget.sync.teams) {
    final teams? => await teams.whenOpen(),
    null => await widget.vault.whenUnlocked(),
  };

  Future<void> _takeShares() async {
    await _whenVaultsOpen();
    if (!mounted) return;
    for (final shared in await _attachments.fromOtherApps()) {
      bool given;
      do {
        await _whenVaultsOpen();
        if (!mounted) return;
        given = await _give(shared);
      } while (!given && !widget.vault.isUnlocked);
    }
  }

  Future<bool> _give(Shared shared) async {
    final chosen = await askShareTarget(context, shared, tabs: _terminals, hosts: _recentHostsFirst);
    if (chosen == null || !mounted || !widget.vault.isUnlocked) return false;
    switch (chosen) {
      case OpenTerminal(:final tab):
        if (!_tabs.contains(tab)) return false;
        _leavePages();
        _select(tab);
        return _attachments.give(tab.session, shared);
      case HostToConnect(:final host):
        final target = await _targetOf(host, protocol: ConnectionProtocol.ssh);
        if (target == null || !mounted || !widget.vault.isUnlocked) return false;
        _leavePages();
        _giveOnceConnected(_open(target), shared).ignore();
        return true;
    }
  }

  Future<void> _giveOnceConnected(TerminalTab tab, Shared shared) async {
    final session = tab.session;
    final chosen = session.target;
    final ready = Completer<void>();
    void look() {
      if (session.state == SessionState.connected && session.answered && !ready.isCompleted) ready.complete();
    }

    session.addListener(look);
    look();
    await ready.future;
    session.removeListener(look);
    bool given;
    do {
      await widget.vault.whenUnlocked();
      if (!mounted || !_tabs.contains(tab) || session.state != SessionState.connected) return;
      if (!session.target.reachesSameServer(chosen)) return;
      given = await _attachments.give(session, shared);
    } while (!given && !widget.vault.isUnlocked);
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
      onFiles: _openTargetFiles,
    );
    if (mounted && !widget.vault.isUnlocked) widget.openedLink.value ??= address;
  }

  @override
  void dispose() {
    if (sharingSupported) DocumentStore.onShared = null;
    _background
      ..stopListening()
      ..hide().ignore();
    widget.vault.removeListener(_vaultChanged);
    widget.settings.removeListener(_settingsChanged);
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
    _tabCount.dispose();
    _connectedHosts.dispose();
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  void _readVault() {
    if (!widget.vault.isUnlocked) return;
    _prefs = widget.vault.preferences;
    for (final tab in _terminals) {
      tab.session.autoReconnect = TerminalOptions.of(_prefs).autoReconnect;
      tab.session.readServerHistory(_prefs.readsServerHistory);
      tab.session.readUsage(_prefs.serverUsage ?? true);
    }
    for (final workspace in _workspaces) {
      if (_savedOf(workspace) case final saved?) workspace.name = saved.name;
    }
  }

  void _vaultChanged() {
    _noteConnectedHosts();
    setState(() {
      if (!widget.vault.isUnlocked) _typeTogether(const {});
      _readVault();
    });
    if (!widget.vault.isUnlocked) return;
    _stopDeletedForwards();
    _deleteDatabasesOfDeletedHosts();
  }

  void _deleteDatabasesOfDeletedHosts() {
    if (!widget.vault.isUnlocked) return;
    for (final vault in widget.vault.allVaults.where((vault) => vault.takesChanges)) {
      final left = vault.databasesOfDeletedHosts;
      if (left.isNotEmpty) vault.putAll(const [], deleting: [for (final entry in left) entry.id]).ignore();
    }
  }

  void _stopDeletedForwards() {
    final deleted = [
      for (final id in _forwards.runningIds)
        if (widget.vault.allVaults.every((vault) => vault.forwards.every((rule) => vault.refTo(rule.id) != id))) id,
    ];
    for (final id in deleted) {
      _forwards.stop(id).ignore();
    }
  }

  void _settingsChanged() => setState(() {});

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
      _strip.insert(after == null ? _strip.length : _strip.indexOf(_placeOf(after)!) + 1, tab);
      _current = tab;
    });
    _tabCount.value = _tabs.length;
    tab.changes.addListener(_reportConnections);
    _reportConnections();
  }

  List<SessionTab> get _latestFirst => {..._lastUsed.reversed, ..._tabs}.toList();

  void _select(SessionTab? tab) => setState(() {
    _current = tab;
    if (tab is TerminalTab) _workspaceOf(tab)?.active = tab;
  });

  void _showSection(DeskSection section) => setState(() {
    _section = section;
    _current = null;
  });

  void _showSettings(SettingsCategory category) {
    _showSection(DeskSection.settings);
    WidgetsBinding.instance.addPostFrameCallback((_) => _settingsPage.currentState?.open(category));
  }

  void _newConnection() => showQuickConnect(
    context,
    widget.vault,
    asDialog: isDesktopLayout(context),
    recentOf: widget.vault,
    onConnect: _open,
    onFiles: _openTargetFiles,
  );

  List<SessionTab> get _stops => isDesktopLayout(context) ? _strip.map(_shownIn).toList() : _tabs;

  void _cycle(int step) {
    final stops = [null, ..._stops];
    _select(stops[(stops.indexOf(_current) + step) % stops.length]);
  }

  void _swipe(int step) {
    final current = _current;
    if (current != null) _select(_tabs[(_tabs.indexOf(current) + step) % _tabs.length]);
  }

  void _goToTab(int number) {
    final stops = _stops;
    if (stops.isEmpty) return;
    if (number == 9) return _select(stops.last);
    if (number <= stops.length) _select(stops[number - 1]);
  }

  void _move(StripTab tab, StripTab beside, {required bool after}) => setState(() {
    _lift(tab);
    final at = beside is WorkspaceTab ? _placeOf(beside.active)! : beside;
    _strip.insert(_strip.indexOf(at) + (after ? 1 : 0), tab);
  });

  void _lift(StripTab tab) {
    final workspace = tab is TerminalTab ? _workspaceOf(tab) : null;
    if (workspace == null) {
      _strip.remove(tab);
      return;
    }
    _typeTogether(_broadcast.difference({tab}));
    final place = workspace.panes.indexOf(tab as TerminalTab);
    workspace.root = workspace.root.without(tab)!;
    final left = workspace.panes;
    if (workspace.active == tab) {
      final beside = left[min(place, left.length - 1)];
      workspace.active = _broadcast.contains(beside) ? beside : left.where(_broadcast.contains).firstOrNull ?? beside;
    }
    if (left.length == 1) _strip[_strip.indexOf(workspace)] = left.single;
  }

  void _takeOut(TerminalTab tab) => setState(() {
    final at = _strip.indexOf(_workspaceOf(tab)!);
    _lift(tab);
    _strip.insert(at + 1, tab);
    _current = tab;
  });

  void _putBeside(TerminalTab target, PaneSide side, TerminalTab dragged) {
    final workspace = _workspaceOf(target);
    if (workspace != null && workspace.panes.contains(dragged)) {
      workspace.root = workspace.root.without(dragged)!.withBeside(target, side, dragged);
      return;
    }
    _typeTogether(_broadcast.difference({dragged, if (workspace == null) target}));
    _lift(dragged);
    if (workspace != null) {
      workspace.root = workspace.root.withBeside(target, side, dragged);
      return;
    }
    _strip[_strip.indexOf(target)] = WorkspaceTab(PaneLeaf(target).withBeside(target, side, dragged), active: target);
  }

  bool _acceptsBeside(TerminalTab target, StripTab dragged) {
    if (dragged is! TerminalTab || dragged == target) return false;
    final panes = _workspaceOf(target)?.panes ?? const [];
    return panes.length < PaneNode.most || panes.contains(dragged);
  }

  static bool _isIn(StripTab place, StripTab tab) => tab is SessionTab && _sessionsIn(place).contains(tab);

  PaneSide _roomierSide(TerminalTab tab) => _workspaceOf(tab)?.root.roomierSide(tab) ?? PaneSide.end;

  void _dropBeside(TerminalTab target, PaneSide side, TerminalTab dragged) {
    if (!_acceptsBeside(target, dragged)) return;
    setState(() {
      _putBeside(target, side, dragged);
      _workspaceOf(target)!
        ..active = dragged
        ..focusMode = false;
      _current = dragged;
    });
  }

  WorkspaceTab? _group(PaneNode<TerminalTab> root) {
    final panes = root.panes;
    _current = panes.first;
    if (panes.length < 2) return null;
    panes.forEach(_lift);
    final workspace = WorkspaceTab(root, active: panes.first);
    _strip.add(workspace);
    return workspace;
  }

  void _addTo(WorkspaceTab workspace, List<TerminalTab> tabs) {
    final added = tabs.take(PaneNode.most - workspace.panes.length).toList();
    if (added.isEmpty) return;
    added.forEach(_lift);
    workspace
      ..root = added.fold(workspace.root, (root, tab) => root.withAdded(tab))
      ..active = added.first
      ..focusMode = false;
    _current = added.first;
  }

  void _toggleLayout(TerminalTab tab) => setState(() {
    final workspace = _workspaceOf(tab);
    if (workspace != null) {
      workspace
        ..active = tab
        ..focusMode = !workspace.focusMode;
      _current = tab;
      return;
    }
    if (_newestAloneBesides(tab) case final newest?) _putBeside(tab, PaneSide.end, newest);
  });

  TerminalTab? _newestAloneBesides(TerminalTab tab) =>
      _strip.whereType<TerminalTab>().where((other) => other != tab).lastOrNull;

  void _typeTogether(Set<TerminalTab> tabs) {
    for (final tab in _broadcast) {
      tab.session.alsoTypedIn = const [];
    }
    _broadcast = tabs.length < 2 ? const {} : tabs;
    for (final tab in _broadcast) {
      tab.session.alsoTypedIn = [
        for (final other in _broadcast)
          if (other != tab) other.session,
      ];
    }
  }

  void _setTyping(TerminalTab tab, {required bool on}) {
    final receiving = on ? {..._broadcast, tab} : _broadcast.difference({tab});
    setState(() => _typeTogether(receiving));
    if (on || tab != _current) return;
    final next = _workspaceOf(tab)?.panes.where(receiving.contains).firstOrNull;
    if (next != null) _select(next);
  }

  void _toggleBroadcast(WorkspaceTab workspace) =>
      setState(() => _typeTogether(workspace.panes.any(_broadcast.contains) ? const {} : workspace.panes.toSet()));

  Future<void> _chooseBroadcast(TerminalTab tab) async {
    final t = AppLocalizations.of(context);
    final chosen = await chooseTerminals(
      context,
      title: t.broadcastInput,
      tabs: _terminals.toList(),
      ticked: {tab, ..._broadcast},
      action: t.typeInTerminals,
      least: 2,
    );
    if (chosen == null || !mounted || !widget.vault.isUnlocked) return;
    setState(() => _typeTogether(chosen.where(_tabs.contains).toSet()));
  }

  Future<void> _close(List<SessionTab> closing) async {
    final unsaved = _unsavedIn(closing);
    if (unsaved.isNotEmpty && (!await _confirmDiscard(unsaved) || !mounted)) return;
    final interrupted = closing.where((tab) => tab.closingInterrupts).toList();
    if (interrupted.isNotEmpty && unsaved.isEmpty) {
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
        final workspace = _workspaceOf(tab);
        final place = _strip.indexOf(_placeOf(tab)!);
        if (tab is TerminalTab) _typeTogether(_broadcast.difference({tab}));
        _lift(tab);
        if (_current != tab) continue;
        _current = !desktop || _strip.isEmpty
            ? null
            : workspace?.active ?? _shownIn(_strip[place == 0 ? 0 : place - 1]);
      }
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
    final unsaved = _unsavedIn(_tabs);
    final t = AppLocalizations.of(context);
    final sure = unsaved.isNotEmpty
        ? await _confirmDiscard(unsaved)
        : count == 0 || await _confirm(title: t.quitTitle, body: t.quitBody(count), action: t.closeSession);
    if (!sure) return AppExitResponse.cancel;
    await _commands.save().onError<FileSystemException>((_, _) {});
    await _endConnections();
    await _endLogs();
    return AppExitResponse.exit;
  }

  static Set<String> _unsavedIn(Iterable<SessionTab> tabs) => {
    for (final tab in tabs.whereType<FilesTab>())
      for (final server in {tab.browser, ...tab.browser.shownServers}) ...server.unsaved,
  };

  Future<void> _windDown() async {
    await _commands.save();
    await _endConnections();
  }

  Future<void> _endConnections() async {
    _forwards.stopAll().ignore();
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
      unsaved: _unsavedIn(_tabs).toList(),
    );
  }

  Future<void> _endLogs() => widget.logs.closeAll().timeout(const Duration(seconds: 1), onTimeout: () {});

  Future<void> _leaveApp() async {
    await _endLogs();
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
    final besides = [
      for (final tab in _tabs)
        if (tab is FilesTab || tab is DatabasesTab)
          if (tab.open && tab.connections.where(counted.add).toList().isNotEmpty) tab,
    ];
    return [...terminals, ...besides];
  }

  void _reportConnections() {
    if (_reporting) return;
    _reporting = true;
    scheduleMicrotask(() {
      _reporting = false;
      if (!mounted) return;
      _noteConnectedHosts();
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
      _background.tellWaiting(AppLocalizations.of(context), {
        for (final tab in _tabs)
          if (tab.waitsForUser) tab: tab.title,
      }, inFront: _inFront).ignore();
      if (_forwards.working || open.any((tab) => tab.state == SessionState.connected)) {
        _background.askForNotifications().ignore();
      }
    });
  }

  void _noteConnectedHosts() {
    final connected = {
      for (final tab in _terminals)
        if (tab.state == SessionState.connected) ?widget.vault.refNow(hostIdOf(tab.session)),
    };
    if (!setEquals(connected, _connectedHosts.value)) _connectedHosts.value = connected;
  }

  static bool get _inFront => switch (WidgetsBinding.instance.lifecycleState) {
    null || AppLifecycleState.resumed || AppLifecycleState.inactive => true,
    _ => false,
  };

  void _leavePages() => Navigator.of(
    context,
  ).popUntil((route) => route.isFirst || route is PopupRoute || route.popDisposition == RoutePopDisposition.doNotPop);

  void _openFromNotification({required bool waiting}) {
    final open = _openTabs;
    final others = _forwards.running + _transferringBesides(open).length;
    final tab = waiting
        ? _tabs.where((tab) => tab.waitsForUser).singleOrNull
        : others == 0
        ? open.singleOrNull
        : null;
    if (widget.vault.isUnlocked) _leavePages();
    if (tab != null) return _select(tab);
    if (!isDesktopLayout(context)) _showSection(DeskSection.connections);
  }

  String? _tappedHost;

  Future<void> _openFromShortcut() async {
    if (!hostShortcutsSupported) return;
    _tappedHost = await HostShortcuts.takeOpened() ?? _tappedHost;
    await _whenVaultsOpen();
    final id = _tappedHost;
    _tappedHost = null;
    if (id == null || !mounted) return;
    _leavePages();
    final place = widget.vault.placeOf(id);
    if (place == null || widget.vault.refNow(id) != id) return _say(AppLocalizations.of(context).homeScreenHostGone);
    await _connectHost(place);
  }

  void _disconnectAll() {
    _disconnects++;
    _forwards.stopAll().ignore();
    for (final tab in _terminals.where((tab) => tab.open)) {
      tab.session.disconnect();
    }
    TransferCenter.instance.disconnectAll();
    for (final tab in _tabs.whereType<FilesTab>()) {
      tab.disconnect();
    }
    for (final tab in _tabs.whereType<DatabasesTab>()) {
      tab.databases.disconnect();
    }
  }

  AppShortcuts get _shortcuts => widget.settings.value.shortcuts;

  String? _keysOf(AppCommand command) => _shortcuts.of(command).map(command.labelOf).firstOrNull;

  void _toggleSnippets() {
    final current = _current;
    if (current is! TerminalTab) return;
    if (!isDesktopLayout(context)) {
      _runSnippet(current.session);
    } else {
      setState(() => _side = _side == null ? SidePanelView.snippets : null);
    }
  }

  bool get _sidebarCollapsed => !sidebarFits(context) || widget.settings.value.sidebarCollapsed;

  void _toggleSidebar() => sidebarFits(context)
      ? widget.settings
            .update(widget.settings.value.copyWith(sidebarCollapsed: !widget.settings.value.sidebarCollapsed))
            .ignore()
      : showSidebarOver(context, (over) => _sidebar(over, collapsed: false, first: () => Navigator.pop(over)));

  double get _contentWidth {
    final media = MediaQuery.of(context);
    final sidebar = _sidebarCollapsed ? DesktopSidebar.railWidth : DesktopSidebar.width;
    return media.size.width - media.padding.horizontal - sidebar;
  }

  double get _tabBarWidth {
    final besideButtons = _contentWidth - WindowFrame.buttonsWidth(context);
    return besideButtons >= _narrowestTabsInTitleBar ? besideButtons : _contentWidth;
  }

  bool get _tabsInTitleBar => WindowFrame.isAround(context) && _tabBarWidth < _contentWidth;

  bool get _sidePanelFits => _contentWidth - DeviceSettings.narrowestSidePanel >= _narrowestTerminal;

  void _showSide(SidePanelView view) => setState(() => _side = _side == view ? null : view);

  bool _onKey(KeyEvent event) {
    if (event is! KeyDownEvent || !mounted || !_onTop || !widget.vault.isUnlocked) return false;
    final command = _shortcuts.commandFor(event);
    if (command == null || !_takesKey(event)) return false;
    if (command == AppCommand.goToTab) {
      _goToTab(AppCommand.digits.indexOf(event.logicalKey) + 1);
    } else {
      _actionOf(command)?.call();
    }
    return true;
  }

  bool _takesKey(KeyEvent event) {
    final command = _shortcuts.commandFor(event);
    if (command == null || command.runsInTerminal) return false;
    return !command.goesToProgramWhenIdle || _actionOf(command) != null;
  }

  VoidCallback? _actionOf(AppCommand command) {
    final current = _current;
    final terminal = current is TerminalTab ? current : null;
    final session = terminal?.session;
    final workspace = _shownWorkspace;
    final desktop = isDesktopLayout(context);
    return switch (command) {
      AppCommand.commandPalette => _openPalette,
      AppCommand.switchTab => _openSwitcher,
      AppCommand.newConnection => _newConnection,
      AppCommand.localTerminal => _shells.isEmpty ? null : () => _openLocal(_shells.first),
      AppCommand.serialConnection => serialSupported ? _openSerial : null,
      AppCommand.settings => () => _showSection(DeskSection.settings),
      AppCommand.keyboardShortcuts => () => _showSettings(SettingsCategory.shortcuts),
      AppCommand.toggleSidebar => desktop ? _toggleSidebar : null,
      AppCommand.lock => widget.vault.lock,
      AppCommand.nextTab => _tabs.isEmpty ? null : () => _cycle(1),
      AppCommand.previousTab => _tabs.isEmpty ? null : () => _cycle(-1),
      AppCommand.moveTabBack => _moving(-1),
      AppCommand.moveTabForward => _moving(1),
      AppCommand.goToTab => null,
      AppCommand.closeTab => current == null ? null : () => _close([current]),
      AppCommand.duplicateTab => terminal == null || !_canDuplicate(terminal) ? null : () => _duplicate(terminal),
      AppCommand.renameTab => terminal == null ? null : () => _rename(terminal),
      AppCommand.reconnect => current == null || current is LogTab ? null : () => _reconnect(current),
      AppCommand.files =>
        session == null || !session.isSsh || session.state != SessionState.connected
            ? _pickFiles
            : () => _openFilesOf(session),
      AppCommand.splitBeside => _splitting(terminal, PaneSide.end),
      AppCommand.splitBelow => _splitting(terminal, PaneSide.below),
      AppCommand.paneLeft => _movingIn(workspace, PaneSide.start),
      AppCommand.paneRight => _movingIn(workspace, PaneSide.end),
      AppCommand.paneAbove => _movingIn(workspace, PaneSide.above),
      AppCommand.paneBelow => _movingIn(workspace, PaneSide.below),
      AppCommand.paneLarge => workspace == null ? null : () => _toggleLayout(workspace.active),
      AppCommand.paneGrow => _resizing(workspace, 1),
      AppCommand.paneShrink => _resizing(workspace, -1),
      AppCommand.broadcast => switch (workspace) {
        final workspace? => () => _toggleBroadcast(workspace),
        null when _broadcast.isNotEmpty => () => setState(() => _typeTogether(const {})),
        null => terminal == null || _terminals.length < 2 ? null : () => _chooseBroadcast(terminal),
      },
      AppCommand.saveWorkspace =>
        workspace != null
            ? () => _saveWorkspace(workspace)
            : _terminals.any((tab) => _savableId(tab) != null)
            ? _saveTabs
            : null,
      AppCommand.snippets => session == null ? null : _toggleSnippets,
      AppCommand.commandHistory =>
        session == null ? null : () => desktop ? _showSide(SidePanelView.commands) : _showCommands(session),
      AppCommand.appearance => session == null ? null : () => _showAppearance(session),
      _ => session == null ? null : () => session.panel?.run(command),
    };
  }

  bool _canDuplicate(TerminalTab tab) =>
      tab.session.container == null && tab.session.target.protocol != ConnectionProtocol.serial;

  VoidCallback? _splitting(TerminalTab? tab, PaneSide side) {
    if (tab == null || !isDesktopLayout(context) || !_canDuplicate(tab)) return null;
    if ((_workspaceOf(tab)?.panes.length ?? 1) >= PaneNode.most) return null;
    return () async {
      final added = await _duplicate(tab);
      if (added != null && mounted && _tabs.contains(tab) && _tabs.contains(added)) _dropBeside(tab, side, added);
    };
  }

  VoidCallback? _movingIn(WorkspaceTab? workspace, PaneSide leftIsStart) {
    if (workspace == null) return null;
    final mirrored = Directionality.of(context) == TextDirection.rtl;
    final side = switch (leftIsStart) {
      PaneSide.start when mirrored => PaneSide.end,
      PaneSide.end when mirrored => PaneSide.start,
      _ => leftIsStart,
    };
    return () {
      final next = workspace.focusMode ? _listed(workspace, side) : workspace.root.neighbour(workspace.active, side);
      if (next != null) _select(next);
    };
  }

  VoidCallback? _moving(int step) {
    final place = _placeOf(_current);
    if (place == null || !isDesktopLayout(context)) return null;
    final beside = _strip.indexOf(place) + step;
    if (beside < 0 || beside >= _strip.length) return null;
    return () => _move(place, _strip[beside], after: step > 0);
  }

  static const _resizeStep = 0.05;

  VoidCallback? _resizing(WorkspaceTab? workspace, int direction) => workspace == null || workspace.focusMode
      ? null
      : () => setState(() => workspace.root.grow(workspace.active, direction * _resizeStep));

  TerminalTab? _listed(WorkspaceTab workspace, PaneSide side) {
    if (side.axis == Axis.horizontal) return null;
    final panes = workspace.panes;
    return panes.elementAtOrNull(panes.indexOf(workspace.active) + (side.first ? -1 : 1));
  }

  Future<bool> _askHostKey({
    required ConnectionTarget target,
    required KnownHost presented,
    required HostKeyStatus status,
    KnownHost? previous,
  }) async {
    final (:mayTrust, status: _, previous: _) = await _known.checkFor(target, presented);
    if (!mounted) return false;
    return showHostKeyDialog(
      context,
      target: target,
      presented: presented,
      status: status,
      previous: previous,
      mayTrust: mayTrust,
    );
  }

  Future<List<String>?> _askLogin({
    required ConnectionTarget target,
    required String name,
    required String instruction,
    required List<SSHUserInfoPrompt> prompts,
  }) async => mounted
      ? showLoginPromptDialog(context, target: target, name: name, instruction: instruction, prompts: prompts)
      : null;

  Future<Uint8List> _useSecurityKey(SecurityKeyPair key, SignRequest request) =>
      widget.vault.whileUnlocked(until: request.closed, (span) async {
        final keys = mounted ? SecurityKeysScope.of(context) : null;
        final answer = await _questions.run(
          () async => keys?.prompts.run(
            () async =>
                span.isOver || !mounted ? null : askSecurityKeyToSign(context, keys, key, request, during: span),
          ),
        );
        if (answer == null || span.isOver) throw const SignerException(ConnectProblem.keyNotConfirmed);
        return key.signature(authenticatorData: answer.authenticatorData, signature: answer.signature);
      });

  void _keepKnowing(ConnectionTarget target) {
    final addresses = '${target.addresses}';
    _connectedAddresses.add(addresses);
    widget.connector.knownHosts.hold(addresses, target.addresses);
  }

  Future<SSHClient> _connect(
    ConnectionTarget target, {
    void Function(SSHClient client)? onClient,
    bool attended = true,
  }) {
    _keepKnowing(target);
    SSHClient? latest;
    Future<T> question<T>(T declined, Future<T> Function() ask, {Future<void> Function(T answer)? whenAnswered}) =>
        _questions.run(() async {
          await widget.vault.whenUnlocked();
          bool ended() => !mounted || (latest?.isClosed ?? false);
          if (ended()) return declined;
          final answer = await ask();
          if (ended()) return declined;
          await whenAnswered?.call(answer);
          return answer;
        });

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
              () async =>
                  (await _known.checkFor(target, presented)).status == HostKeyStatus.trusted ||
                  await _askHostKey(target: target, presented: presented, status: status, previous: previous),
              whenAnswered: (trusted) async {
                if (trusted) await _known.trust(target.knownAddress, presented);
              },
            ),
      askLogin: ({required target, required name, required instruction, required prompts}) =>
          question(null, () => _askLogin(target: target, name: name, instruction: instruction, prompts: prompts)),
      askToSign: attended ? signWithoutAsking : null,
    );
  }

  Future<SSHClient> _connectFor(BuildContext context, HostPlace place) async {
    final target = await _targetOf(place, protocol: ConnectionProtocol.ssh, startup: StartupSnippet.none);
    if (target == null) throw const ForwardException(ForwardProblem.connectFailed);
    return _connect(target);
  }

  KnownHosts get _known => widget.connector.knownHosts;

  RuleConnect _connectRule(BuildContext context, HostPlace place, {bool startsItself = false}) {
    ConnectionTarget? target;
    return ({required attended}) async {
      final signIn = target ??= await _targetOfRule(place);
      if (signIn == null) throw const ForwardCancelled();
      if (attended) return _connect(signIn, attended: !(startsItself && signIn.usesSecurityKey));
      _keepKnowing(signIn);
      return widget.connector.connect(
        signIn,
        askUser: false,
        promptHostKey: ({required target, required presented, required status, previous}) async => false,
      );
    };
  }

  Future<ConnectionTarget?> _targetOfRule(HostPlace place) async {
    if (!mounted) return null;
    Future<ConnectionTarget?> of({required bool asks}) => connectionTargetFor(
      context,
      widget.vault.latestOf(place).vault,
      place.host,
      protocol: ConnectionProtocol.ssh,
      startup: StartupSnippet.none,
      asks: asks,
    );
    final saved = await of(asks: false);
    return saved ??
        await _questions.run(() async {
          while (mounted) {
            final answered = await of(asks: true);
            if (answered != null || widget.vault.isUnlocked) return answered;
            await widget.vault.whenUnlocked();
          }
          return null;
        });
  }

  Future<void> _startForwards() async {
    await widget.settings.loaded;
    await widget.vault.whenUnlocked();
    if (!mounted) return;
    final rules = widget.vault.forwards.where(widget.settings.value.startsHere).toList();
    widget.settings
        .update(widget.settings.value.copyWith(forwardsAtStart: {for (final rule in rules) rule.id}))
        .ignore();
    await _forwards.startAll([
      for (final rule in rules)
        if (widget.vault.entry<HostEntry>(rule.hostId) case final host? when host.isSsh)
          (id: rule.id, rule: rule, connect: _connectRule(context, widget.vault.at(host), startsItself: true)),
    ], keepTrying: true);
  }

  Future<bool> _keyOpens(BuildContext context, HostPlace place) async {
    final target = await _targetOf(place, protocol: ConnectionProtocol.ssh, startup: StartupSnippet.none);
    return target != null && await widget.connector.acceptsKey(target, promptHostKey: _askHostKey);
  }

  Future<ConnectionTarget?> _targetOf(
    HostPlace place, {
    ConnectionProtocol? protocol,
    StartupSnippet startup = StartupSnippet.askForValues,
    ConnectionTarget? reconnecting,
  }) => connectionTargetFor(
    context,
    place.vault,
    place.host,
    protocol: protocol,
    startup: startup,
    reconnecting: reconnecting,
  );

  Future<void> _connectHost(HostPlace place) async {
    final target = await _targetOf(place);
    if (target != null && mounted && widget.vault.isUnlocked) _open(target);
  }

  TerminalTab _open(ConnectionTarget target, {String? runOnce, SessionTab? after}) {
    final place = widget.vault.placeOf(target.hostId), host = place?.host;
    final options = TerminalOptions.of(_prefs);
    final session = TerminalSession(target, scrollback: options.scrollback)
      ..vault = widget.vault
      ..runOnce = runOnce
      ..autocomplete = _prefs.autocomplete ?? true
      ..readsServerHistory = _prefs.readsServerHistory
      ..readsUsage = _prefs.serverUsage ?? true
      ..autoReconnect = options.autoReconnect
      ..markText = _markText
      ..hostName = host?.name
      ..os = host?.os
      ..tint = host?.tint;
    if (target.hostId case final hostRef? when host != null) {
      session.onCommand = (command) => _commands.add(hostRef, command);
    }
    if (host != null && host.os == null && host.isSsh && (widget.vault.preferences.detectSystem ?? true)) {
      session.onOsDetected = (os) {
        final (:vault, host: latest) = widget.vault.latestOf(place!);
        if (vault.entry<HostEntry>(latest.id) == null || latest.os != null || !vault.takesChanges) return;
        final detected = HostEntry.fromJson(latest.id, {...latest.dataJson(), 'os': os.name});
        vault.putAll(const [], refreshed: [detected]).ignore();
      };
    }
    final tab = TerminalTab(session);
    _add(tab, after: after);
    if (target.protocol != ConnectionProtocol.local) recordHistory(widget.vault, session);
    unawaited(_start(tab));
    return tab;
  }

  void _openContainer(TerminalSession shownBeside, ServerContainer container, ContainerView view) {
    final origin = shownBeside.container?.origin ?? shownBeside;
    final monitor = shownBeside.containers;
    if (monitor == null) return;
    final t = AppLocalizations.of(context);
    final session =
        TerminalSession(
            origin.target.withoutMosh(),
            scrollback: TerminalOptions.of(_prefs).scrollback,
            container: (origin: origin, command: dockerCommand(monitor.access, view.argumentsFor(container.id))),
          )
          ..vault = widget.vault
          ..markText = _markText
          ..title = view == ContainerView.logs ? t.containerLogsOf(container.name) : container.name
          ..hostName = origin.hostName
          ..os = origin.os
          ..tint = origin.tint;
    final tab = TerminalTab(session);
    _add(tab, after: _terminals.where((tab) => tab.session == origin).firstOrNull);
    unawaited(_start(tab));
  }

  void _openDatabases(TerminalSession shownBeside, {ServerContainer? container}) {
    final session = shownBeside.container?.origin ?? shownBeside;
    final opened = session.target;
    bool isShown(DatabasesTab tab) =>
        tab.origin == session && (container == null || tab.databases.open?.access.place.container?.id == container.id);
    final before = _tabs.whereType<DatabasesTab>().where(isShown).firstOrNull;
    if (before != null) return _select(before);
    final own = _keptOnItsServer(({required asks}) async => session.target, opened: opened);
    final databases = ServerDatabases(
      ServerLink(shared: () => _clientOf(session, opened), own: (opening) => own(opening, attended: true)),
      vault: widget.vault,
      hostId: opened.hostId,
    );
    _add(
      DatabasesTab(
        databases,
        origin: session,
        serverName: session.hostName ?? labelAtSite(opened.label, opened.site?.name),
        serverIsAddress: session.hostName == null,
      ),
      after: _terminals.where((tab) => tab.session == session).firstOrNull,
    );
    (container == null ? databases.find() : databases.openContainer(container)).ignore();
  }

  Future<bool> _mayCloseDatabase(OpenDatabase database) async {
    if (!database.closingInterrupts) return true;
    final t = AppLocalizations.of(context);
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t.closeDatabaseTitle(database.name)),
        content: Text(t.closeDatabaseBody),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t.cancel)),
          FilledButton(
            key: const ValueKey('confirmCloseDatabase'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(t.closeSession),
          ),
        ],
      ),
    );
    return (sure ?? false) && mounted;
  }

  Future<void> _start(TerminalTab tab) async {
    final session = tab.session;
    if (widget.settings.value.sessionLogs) {
      final log = await _startLog(session.target);
      if (!mounted || !_tabs.contains(tab)) return log?.close();
      session.log = log;
      _stopLogsWhenOff();
    }
    await session.start(widget.connector, _askHostKey);
  }

  void _stopLogsWhenOff() {
    if (widget.settings.value.sessionLogs) return;
    for (final TerminalTab(:session) in _terminals) {
      session.log?.close().ignore();
      session.log = null;
    }
  }

  static const _longestWaitForLog = Duration(seconds: 3);

  Future<SessionLog?> _startLog(ConnectionTarget target) async {
    final starting = widget.logs.start(label: target.label, hostId: target.hostId);
    try {
      return await starting.timeout(_longestWaitForLog);
    } on TimeoutException {
      starting.then((late) => late.close()).ignore();
      return null;
    } catch (_) {
      return null;
    }
  }

  Widget _logsOf(HostPlace? host) =>
      LogsPage(logs: widget.logs, vault: widget.vault, settings: widget.settings, host: host);

  void _openLogsOf(HostPlace place) => isDesktopLayout(context)
      ? _openLogTab(AppLocalizations.of(context).logOf(place.host.name), (_) => _logsOf(place))
      : openLogs(context, logs: widget.logs, vault: widget.vault, settings: widget.settings, host: place);

  Future<void> _openLogTab(String title, LogPageBuilder page) {
    final tab = LogTab(title, page);
    _add(tab);
    return tab.closed;
  }

  void _showLogs(TerminalTab tab) {
    if (isDesktopLayout(context)) {
      _select(tab);
      return setState(() => _side = SidePanelView.logs);
    }
    openLogs(
      context,
      logs: widget.logs,
      vault: widget.vault,
      settings: widget.settings,
      host: widget.vault.placeOf(tab.session.target.hostId),
    );
  }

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
    final place = widget.vault.placeOf(session.target.hostId);
    if (place == null) {
      return _maySignInAgain(session) && canSignInAgain(session) ? _signInAgain(session) : session.target;
    }
    return _targetOf(place, protocol: session.target.protocol, reconnecting: session.target);
  }

  Future<ConnectionTarget?> _signInAgain(TerminalSession session) => signInAgain(
    context,
    _vaultOf(session.target)!,
    session.target,
    problem: session.problem!,
    via: session.problemVia,
  );

  Vault? _vaultOf(ConnectionTarget target) => widget.vault.vaultWith(target.sharedVault);

  bool _maySignInAgain(TerminalSession session) => _vaultOf(session.target) != null;

  Future<void> _reconnect(SessionTab tab) async {
    switch (tab) {
      case LogTab():
        return;
      case FilesTab():
        tab.reconnect();
      case DatabasesTab(:final databases):
        databases.reconnect();
      case TerminalTab(:final session) when session.container != null:
        await session.reconnect();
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

  Future<TerminalTab?> _duplicate(TerminalTab tab) async {
    final session = tab.session;
    final target = session.wasConnected ? session.target : await _freshTarget(tab);
    if (target == null || !mounted) return null;
    final copy = _open(target, after: _tabs.contains(tab) ? tab : null);
    copySavedHost(session, copy.session);
    return copy;
  }

  late final _foundShells = localTerminalsSupported ? findLocalShells() : const <LocalShell>[];

  List<LocalShell> get _shells => shellsFor(widget.settings.value, _foundShells);

  void _openLocal(LocalShell shell) =>
      _open(ConnectionTarget.local(shell, localShellName(AppLocalizations.of(context), shell)));

  void _openSerial() => showQuickConnect(
    context,
    widget.vault,
    asDialog: isDesktopLayout(context),
    protocol: ConnectionProtocol.serial,
    onConnect: _open,
  );

  late final _places = ServerPlaces(
    vault: widget.vault,
    browse: (place) => _browse(place).browser,
    runInTerminal: (target, command) => _open(target, runOnce: command, after: _current),
    open: () => openServersOf(_terminals.map((tab) => tab.session), _browserOf),
  );

  bool _reconnectsFiles() => TerminalOptions.of(_prefs).autoReconnect;

  ({FileBrowser browser, ConnectionTarget? Function() opened, _FilesServer Function() server}) _browse(
    HostPlace place,
  ) {
    ConnectionTarget? opened;
    late final FileBrowser browser;
    late _FilesServer server;
    void follow(HostPlace place) {
      server = (label: _places.addressOf(place), agentId: agentOf(place.vault, place.host)?.agentId);
      browser.serverTitle = _places.titleOf(place);
    }

    HostPlace saved() => widget.vault.latestOf(place);

    Future<ConnectionTarget?> latest({required bool asks}) {
      if (!mounted) return Future.value();
      final (:vault, :host) = saved();
      return connectionTargetFor(
        context,
        vault,
        host,
        protocol: ConnectionProtocol.ssh,
        startup: StartupSnippet.none,
        asks: asks,
      );
    }

    browser = filesOver(
      _keptOnItsServer(({required asks}) {
        if (mounted && opened == null) follow(saved());
        return latest(asks: asks);
      }, onOpened: (target) => opened = target),
      autoReconnect: _reconnectsFiles,
    )..terminalTarget = () async => opened ?? await latest(asks: true);
    follow(place);
    return (browser: browser, opened: () => opened, server: () => server);
  }

  OpenConnection _keptOnItsServer(
    Future<ConnectionTarget?> Function({required bool asks}) latest, {
    ConnectionTarget? opened,
    void Function(ConnectionTarget target)? onOpened,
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
          : refusal != null && attended && mounted && widget.vault.isUnlocked && _vaultOf(lastTried!) != null
          ? await signInAgain(
              context,
              _vaultOf(lastTried!)!,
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
        final client = await _connect(target, onClient: opening, attended: attended);
        opened = target;
        onOpened?.call(target);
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

  Future<SSHClient?> _clientOf(TerminalSession session, ConnectionTarget opened) async {
    if (session.target.mosh) return null;
    await session.reconnected();
    return session.target.reachesSameServer(opened) ? session.client : null;
  }

  Future<SftpClient?> _sftpOf(TerminalSession session, ConnectionTarget opened) async {
    final client = await _clientOf(session, opened);
    return client == null ? null : await openSftpOn(client);
  }

  FileBrowser _browserOf(TerminalSession session) {
    final opened = session.target;
    return filesOver(
      _keptOnItsServer(({required asks}) async => session.target, opened: opened),
      shared: () => _sftpOf(session, opened),
      autoReconnect: _reconnectsFiles,
    )..terminalTarget = () async => _onTheServerOf(opened, session.target);
  }

  late final _attachments = Attachments(this, filesOf: _browserOf);

  FilesTab _filesOf(TerminalSession session) {
    final opened = session.target;
    return FilesTab(
      _browserOf(session),
      address: labelAtSite(opened.label, opened.site?.name),
      hostName: session.hostName,
      origin: (session: session, target: opened),
      terminalTarget: () async => _onTheServerOf(opened, session.target),
    );
  }

  void _openFilesOf(TerminalSession session, {String? folder}) {
    final shown = _tabs
        .whereType<FilesTab>()
        .where((tab) => tab.isOver(session) && tab.open && (folder == null || tab.browser.isShown))
        .firstOrNull;
    final files = shown ?? _filesOf(session);
    shown == null ? _add(files) : _select(files);
    if (folder == null) return;
    final page = files.page.currentState;
    page == null ? files.browser.open(folder).ignore() : page.showFolder(folder);
  }

  void _openFolderOf(TerminalSession shownBeside, String folder) =>
      _openFilesOf(shownBeside.container?.origin ?? shownBeside, folder: folder);

  void _openHostFiles(HostPlace place) {
    final (:browser, :opened, :server) = _browse(place);
    final (:vault, :host) = place;
    final saved = vault.entry<HostEntry>(host.id) != null;
    _addFiles(
      FilesTab(
        browser,
        address: _places.titleOf(place),
        hostName: saved ? host.name : null,
        terminalTarget: () => _terminalOf(place, opened()),
      ),
      server: server,
      hostId: saved ? vault.refTo(host.id) : null,
    );
  }

  Future<ConnectionTarget?> _terminalOf(HostPlace place, ConnectionTarget? files) async {
    final target = await _targetOf(widget.vault.latestOf(place));
    final leadsElsewhere =
        files != null && target?.protocol == ConnectionProtocol.ssh && !target!.reachesSameAddress(files);
    return leadsElsewhere ? files : target;
  }

  void _openTargetFiles(ConnectionTarget target) {
    Future<ConnectionTarget?> same() async => target;
    _addFiles(
      FilesTab(
        filesOver(_keptOnItsServer(({required asks}) => same()), autoReconnect: _reconnectsFiles)
          ..terminalTarget = same,
        address: labelAtSite(target.label, target.site?.name),
        terminalTarget: same,
      ),
      server: () => (label: target.label, agentId: target.site?.agentId),
      hostId: _savedRefOf(target),
    );
  }

  void _addFiles(FilesTab tab, {required _FilesServer Function() server, required String? hostId}) {
    tab.onClosed = recordFilesHistory(widget.vault, tab.browser, server: server, hostId: hostId);
    _add(tab);
  }

  Future<void> _openTerminalOf(FilesTab files) async {
    final origin = _terminals.where((tab) => files.isOver(tab.session)).firstOrNull;
    if (origin != null) return _select(origin);
    final target = await files.terminalTarget();
    if (target != null && mounted) _open(target, after: _tabs.contains(files) ? files : null);
  }

  List<SnippetPlace> _snippetsFor(TerminalSession session) {
    bool isOfItsVault(SnippetPlace place) => place.vault.sharedId == session.target.sharedVault;
    final all = [
      for (final vault in widget.vault.allVaults)
        for (final snippet in vault.snippets) (vault: vault, snippet: snippet),
    ];
    return [...all.where(isOfItsVault), ...all.where((place) => !isOfItsVault(place))];
  }

  Future<void> _runSnippet(TerminalSession session) async {
    final choice = await showSnippetPicker(context, widget.vault, sharedVault: session.target.sharedVault);
    if (choice != null && mounted) await _useSnippet(session, choice);
  }

  Future<void> _useSnippet(TerminalSession session, SnippetChoice choice) async {
    switch (choice) {
      case RunHere(:final snippet):
        final command = await snippetCommandToRun(context, snippet);
        if (command != null) session.runTogether(command);
      case PasteHere(:final snippet):
        final filled = await snippetCommandToRun(context, snippet, action: AppLocalizations.of(context).paste);
        final command = filled == null ? null : withoutEnterAtEnd(withoutControlKeys(filled));
        if (command != null && mounted && await confirmSnippetLines(context, session, command)) session.paste(command);
      case RunInTerminals(:final snippet):
        await _runInTerminals(session, snippet);
      case RunOnHosts(:final snippet, :final hosts):
        return _runOnHosts(snippet, hosts);
    }
    session.panel?.focus();
  }

  Future<void> _runInTerminals(TerminalSession session, SnippetEntry snippet) async {
    final t = AppLocalizations.of(context);
    final here = _terminals.where((tab) => tab.session == session).firstOrNull;
    final chosen = await chooseTerminals(
      context,
      title: t.runInTerminalsTitle(snippet.name),
      tabs: _terminals.where((tab) => tab.state == SessionState.connected).toList(),
      ticked: _broadcast.contains(here) ? _broadcast : {...?_workspaceOf(here)?.panes, ?here},
      action: t.runInTerminalsButton,
    );
    if (chosen == null || !mounted || !widget.vault.isUnlocked) return;
    final command = await snippetCommandToRun(context, snippet);
    if (command == null || !mounted) return;
    for (final tab in chosen.where(_tabs.contains)) {
      tab.session.run(command);
    }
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

  Future<void> _runOnHosts(SnippetEntry snippet, List<HostPlace> hosts) async {
    final command = await snippetCommandToRun(context, snippet);
    if (command == null || !mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
    await _openTogether(
      hosts,
      (host) => _targetOf(host, protocol: ConnectionProtocol.ssh, startup: StartupSnippet.onlyWithoutValues),
      runOnce: command,
    );
  }

  Future<bool> _openSideBySide(List<HostPlace> hosts) async {
    WorkspaceTab? into;
    if (isDesktopLayout(context) && _workspaces.isNotEmpty) {
      final chosen = await askWhichWorkspace(context, _workspaces.toList());
      if (chosen == null || !mounted || !widget.vault.isUnlocked) return false;
      into = chosen.workspace;
    }
    _openTogether(hosts, _targetOf, into: into).ignore();
    return true;
  }

  Future<void> _addHostBeside(TerminalTab tab) async {
    final t = AppLocalizations.of(context);
    Future<void> beside(FutureOr<ConnectionTarget?> target) async {
      final opening = await target;
      if (opening == null || !mounted || !widget.vault.isUnlocked) return;
      final added = _open(opening, after: _tabs.contains(tab) ? tab : null);
      if (_tabs.contains(tab)) _dropBeside(tab, _roomierSide(tab), added);
    }

    await _pickServer(
      hint: t.addHostBeside,
      onHost: (host) => beside(_targetOf(host)),
      others: [
        for (final shell in _shells)
          PaletteItem(
            icon: Icons.terminal_rounded,
            title: localShellName(t, shell),
            kind: t.localTerminal,
            run: () => beside(ConnectionTarget.local(shell, localShellName(t, shell))),
          ),
      ],
    );
  }

  Future<void> _pickFiles() {
    final t = AppLocalizations.of(context);
    return _pickServer(
      hint: t.openFilesOf,
      sshOnly: true,
      onHost: _openHostFiles,
      open: [
        for (final TerminalTab(:session, :title, :titleIsAddress) in _terminals)
          if (session.isSsh && session.state == SessionState.connected)
            PaletteItem(
              icon: Icons.folder_open_rounded,
              title: titleIsAddress ? ltr(labelAtSite(title, session.target.site?.name)) : title,
              kind: t.paletteOpenTab,
              target: PaletteTarget.server,
              run: () => _openFilesOf(session),
            ),
      ],
    );
  }

  Future<void> _pickServer({
    required String hint,
    required void Function(HostPlace place) onHost,
    List<PaletteItem> open = const [],
    List<PaletteItem> others = const [],
    bool sshOnly = false,
  }) {
    final t = AppLocalizations.of(context);
    return showCommandPalette(
      context,
      [
        ...open,
        for (final (:host, :vault) in _recentHostsFirst)
          if (host.isSsh || !sshOnly)
            PaletteItem(
              icon: sshOnly ? Icons.folder_outlined : Icons.dns_outlined,
              title: host.name,
              detail: ltr(host.label),
              kind: t.paletteConnect,
              target: PaletteTarget.server,
              run: () => onHost((vault: vault, host: host)),
            ),
        ...others,
      ],
      hint: hint,
      quick: (query) => sshOnly && (QuickTarget.parse(query)?.telnet ?? true)
          ? null
          : quickConnectItem(
              t,
              widget.vault,
              query,
              (target) => onHost(widget.vault.at(quickHost(widget.vault, target))),
            ),
    );
  }

  List<HostPlace> get _allHosts => [for (final vault in widget.vault.allVaults) ...vault.hosts.map(vault.at)];

  List<HostPlace> get _recentHostsFirst {
    final used = {for (final entry in widget.vault.history) ?entry.hostId};
    return [
      for (final ref in used) ?widget.vault.placeOf(ref),
      ..._allHosts.where((place) => !used.contains(place.vault.refTo(place.host.id))),
    ];
  }

  Future<void> _openTogether(
    List<HostPlace> hosts,
    Future<ConnectionTarget?> Function(HostPlace place) targetOf, {
    String? runOnce,
    bool sideBySide = true,
    WorkspaceTab? into,
  }) async {
    final disconnects = _disconnects;
    final opened = <TerminalTab>[];
    for (final host in hosts) {
      if (_disconnects != disconnects) break;
      final target = await targetOf(host);
      if (!mounted) return;
      if (target != null) opened.add(_open(target, runOnce: runOnce));
    }
    final panes = opened.where(_tabs.contains).take(PaneNode.most).toList();
    if (!sideBySide || panes.isEmpty || !isDesktopLayout(context)) return;
    setState(() => into != null && _strip.contains(into) ? _addTo(into, panes) : _group(PaneNode.grid(panes)));
  }

  WorkspaceEntry? _savedOf(WorkspaceTab workspace) => widget.vault.entry<WorkspaceEntry>(workspace.savedId);

  String? _savedRefOf(ConnectionTarget target) =>
      widget.vault.placeOf(target.hostId) == null ? null : widget.vault.refNow(target.hostId);

  String? _savableId(TerminalTab tab) {
    if (tab.session.container != null) return null;
    final target = tab.session.target;
    return switch (target.localShell) {
      final shell? => WorkspaceEntry.idOfLocalShell(shell.id),
      null => _savedRefOf(target),
    };
  }

  LocalShell? _shellSavedAs(String savedId) => localTerminalsSupported
      ? _shells.where((shell) => WorkspaceEntry.idOfLocalShell(shell.id) == savedId).firstOrNull
      : null;

  Future<Map<TerminalTab, _Place>> _placesOf(Iterable<TerminalTab> tabs) async {
    final savable = tabs.where((tab) => _savableId(tab) != null && _hasShell(tab.session.target)).toList();
    return Map.fromIterables(savable, await Future.wait(savable.map(_placeNow)));
  }

  static bool _hasShell(ConnectionTarget target) =>
      target.protocol == ConnectionProtocol.ssh || target.localShell != null;

  Future<_Place> _placeNow(TerminalTab tab) async {
    final command = _commands.isOn ? tab.session.runningCommand : null;
    return (folder: await tab.session.findFolder(), command: command);
  }

  List<_SavedTab> _shellsElsewhere(WorkspaceTab workspace) {
    final saved = _savedOf(workspace);
    if (saved == null) return const [];
    final open = {for (final tab in workspace.panes) _savableId(tab)};
    return [
      for (final (i, id) in saved.hostIds.indexed)
        if (WorkspaceEntry.localShellOf(id) != null && _shellSavedAs(id) == null && !open.contains(id))
          (
            id: id,
            name: saved.tabNames.elementAtOrNull(i),
            place: (folder: saved.folders.elementAtOrNull(i), command: saved.commands.elementAtOrNull(i)),
          ),
    ];
  }

  WorkspaceEntry? _entryOf(
    PaneNode<TerminalTab> root, {
    String id = '',
    String name = '',
    bool focusMode = false,
    List<_SavedTab> elsewhere = const [],
    Map<TerminalTab, _Place> places = const {},
  }) {
    final kept = root.mapped((tab) => _savableId(tab) == null ? null : tab);
    if (kept == null) return null;
    final tabs = kept.panes;
    final saved = <_SavedTab>[
      for (final tab in tabs)
        (id: _savableId(tab)!, name: tab.session.title, place: places[tab] ?? (folder: null, command: null)),
      ...elsewhere,
    ];
    final count = saved.length;
    final layout = [
      for (var i = tabs.length; i < min(count, PaneNode.most); i++) i,
    ].fold(kept.mapped(tabs.indexOf)!, (layout, i) => layout.withBeside(i - 1, PaneSide.end, i));
    return WorkspaceEntry(
      id: id,
      name: name,
      hostIds: [for (final tab in saved) tab.id],
      tabNames: [for (final tab in saved) tab.name],
      folders: [for (final tab in saved) tab.place.folder],
      commands: [for (final tab in saved) tab.place.command],
      splitTabs: focusMode ? const [] : [for (var i = 0; i < count; i++) i],
      layout: tabs.length <= PaneNode.most ? layout : null,
      focusMode: focusMode,
    );
  }

  String? _contentsOf(WorkspaceTab workspace) {
    final entry = _entryOf(workspace.root, focusMode: workspace.focusMode);
    return entry == null ? null : jsonEncode(entry.dataJson());
  }

  bool _isUnsaved(WorkspaceTab workspace) {
    final contents = _contentsOf(workspace);
    return contents != null && (_savedOf(workspace) == null || contents != workspace.savedAs);
  }

  Set<StripTab> get _changedSinceSaved => {
    for (final workspace in _workspaces)
      if (_savedOf(workspace) != null && _isUnsaved(workspace)) workspace,
  };

  Future<void> _saveWorkspace(WorkspaceTab workspace, {bool asNew = false}) async {
    final t = AppLocalizations.of(context);
    final saved = asNew ? null : _savedOf(workspace);
    final name =
        saved?.name ??
        await askWorkspaceName(
          context,
          title: t.saveAsNewWorkspace,
          current: _savedOf(workspace) == null ? workspace.name ?? '' : '',
        );
    if (name == null || !mounted || !widget.vault.isUnlocked) return;
    final (root, focusMode, contents) = (workspace.root, workspace.focusMode, _contentsOf(workspace));
    final elsewhere = _shellsElsewhere(workspace);
    final places = await _placesOf(root.panes);
    if (!mounted || !widget.vault.isUnlocked) return;
    final entry = _entryOf(
      root,
      id: saved?.id ?? widget.vault.newId(),
      name: name,
      focusMode: focusMode,
      elsewhere: elsewhere,
      places: places,
    );
    if (entry == null) return;
    setState(() {
      workspace
        ..savedId = entry.id
        ..savedAs = contents
        ..name = name;
    });
    final written = await _put(entry, of: root.panes.length + elsewhere.length);
    if (!written && mounted) setState(() => workspace.savedAs = null);
  }

  Future<void> _saveTabs() async {
    final name = await askWorkspaceName(context, title: AppLocalizations.of(context).saveWorkspace);
    if (name == null || !mounted || !widget.vault.isUnlocked) return;
    final tabs = _terminals.toList();
    if (tabs.isEmpty) return;
    final places = await _placesOf(tabs);
    if (!mounted || !widget.vault.isUnlocked) return;
    final entry = _entryOf(PaneNode.grid(tabs), id: widget.vault.newId(), name: name, focusMode: true, places: places);
    if (entry != null) await _put(entry, of: tabs.length);
  }

  Future<bool> _put(WorkspaceEntry entry, {required int of}) async {
    final t = AppLocalizations.of(context);
    try {
      await widget.vault.put(entry);
    } on FileSystemException {
      if (mounted) _say(t.vaultNotCreated);
      return false;
    }
    if (!mounted) return true;
    final kept = entry.hostIds.length;
    _say([t.workspaceSaved(entry.name, kept), if (kept < of) t.workspaceLeftOut(of - kept)].join(' '));
    return true;
  }

  void _say(String message) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));

  Future<void> _openWorkspace(WorkspaceEntry saved) async {
    final disconnects = _disconnects;
    final opened = <int, TerminalTab>{};
    var missing = 0;
    for (final (i, id) in saved.hostIds.indexed) {
      if (_disconnects != disconnects) break;
      final place = widget.vault.placeOf(id);
      final local = place == null ? _localTarget(id) : null;
      if (place == null && local == null) {
        missing++;
        continue;
      }
      final target = local ?? await _targetOf(place!);
      if (!mounted) return;
      if (target == null) continue;
      opened[i] = _openWhereItWas(
        target,
        folder: saved.folders.elementAtOrNull(i),
        command: saved.commands.elementAtOrNull(i),
      )..session.rename(saved.tabNames.elementAtOrNull(i));
    }
    if (missing > 0) _say(AppLocalizations.of(context).workspaceMissing(missing));
    opened.removeWhere((_, tab) => !_tabs.contains(tab));
    if (opened.isEmpty) return;
    final order = {...saved.splitTabs, ...opened.keys};
    final root =
        saved.layout?.mapped((i) => opened[i]) ??
        PaneNode.grid([for (final i in order) ?opened[i]].take(PaneNode.most).toList());
    setState(() {
      final workspace = _group(root);
      if (workspace == null) return;
      workspace
        ..focusMode = saved.layout == null ? saved.splitTabs.length < 2 : saved.focusMode
        ..savedId = saved.id
        ..name = saved.name
        ..savedAs = _contentsOf(workspace);
    });
  }

  TerminalTab _openWhereItWas(ConnectionTarget target, {String? folder, String? command}) {
    if (!_hasShell(target)) return _open(target);
    final startup = target.startupCommand?.trim() ?? '';
    final goBack = folder == null ? null : goToFolder(folder, localShell: target.localShell?.kind);
    final tab = _open(target, runOnce: goBack == null ? null : [goBack, if (startup.isNotEmpty) startup].join('\n'));
    final canType = command != null && !_controls.hasMatch(command) && !tab.session.showsPassword(command);
    if (startup.isEmpty && canType) tab.session.typeOnce = command;
    return tab;
  }

  static final _controls = RegExp(r'[\x00-\x1f\x7f-\x9f]');

  ConnectionTarget? _localTarget(String savedId) {
    final shell = _shellSavedAs(savedId);
    return shell == null ? null : ConnectionTarget.local(shell, localShellName(AppLocalizations.of(context), shell));
  }

  Future<void> _rename(StripTab tab) async {
    switch (tab) {
      case FilesTab() || DatabasesTab() || LogTab():
        return;
      case TerminalTab(:final session):
        final name = await askTabName(context, session.title ?? '');
        if (name != null && _tabs.contains(tab)) setState(() => session.rename(name));
      case WorkspaceTab():
        final saved = _savedOf(tab);
        final name = saved != null
            ? await renameWorkspace(context, widget.vault, saved)
            : await askWorkspaceName(
                context,
                title: AppLocalizations.of(context).renameWorkspace,
                current: tab.name ?? '',
              );
        if (name != null && mounted) setState(() => tab.name = name);
    }
  }

  List<PaletteItem> get _tabItems {
    final t = AppLocalizations.of(context);
    return [
      for (final tab in _latestFirst)
        if (tab != _current)
          PaletteItem(
            icon: switch (tab) {
              FilesTab() => Icons.folder_outlined,
              DatabasesTab() => Icons.storage_outlined,
              LogTab() => Icons.article_outlined,
              TerminalTab() => Icons.terminal_rounded,
            },
            title: tab.titleIsAddress ? ltr(tab.title) : tab.title,
            detail: switch ((_workspaceOf(tab)?.name, tab.program)) {
              (null, null) => null,
              (final workspace, final program) => [?workspace, if (program != null) ltr(program)].join('  '),
            },
            kind: t.paletteOpenTab,
            target: PaletteTarget.server,
            run: () => _select(tab),
          ),
    ];
  }

  void _openSwitcher() {
    final t = AppLocalizations.of(context);
    showCommandPalette(context, _tabItems, hint: t.shortcutSwitchTab, empty: t.paletteNoTabs);
  }

  PaletteItem? _quickItem(String query) => quickConnectItem(
    AppLocalizations.of(context),
    widget.vault,
    query,
    (target) => _connectHost(widget.vault.at(quickHost(widget.vault, target))),
  );

  void _openPalette() {
    final t = AppLocalizations.of(context);
    final current = _current;
    final connected = current is TerminalTab && current.state == SessionState.connected ? current.session : null;
    showCommandPalette(context, [
      ..._tabItems,
      for (final (:host, :vault) in _allHosts)
        PaletteItem(
          icon: Icons.dns_outlined,
          title: host.name,
          detail: ltr(host.label),
          kind: t.paletteConnect,
          target: PaletteTarget.server,
          run: () => _connectHost((vault: vault, host: host)),
        ),
      for (final workspace in widget.vault.workspaces)
        PaletteItem(
          icon: Icons.dashboard_outlined,
          title: workspace.name,
          kind: t.paletteWorkspace,
          run: () => _openWorkspace(workspace),
        ),
      for (final command in AppCommand.values)
        if (command != AppCommand.commandPalette)
          if (_actionOf(command) case final run?)
            PaletteItem(
              icon: commandIcon(command),
              title: commandLabel(t, command),
              kind: t.paletteAction,
              keys: _keysOf(command),
              run: run,
            ),
      for (final (tab, action) in _onlyInMenus)
        if (_describe(t, action, tab) case (_, final icon, final label))
          PaletteItem(icon: icon, title: label, kind: t.paletteAction, run: () => _act(action, tab)),
      for (final (:host, :vault) in _allHosts)
        if (host.isSsh)
          PaletteItem(
            icon: Icons.folder_outlined,
            title: t.filesOfHost(host.name),
            detail: ltr(host.label),
            kind: t.openFiles,
            run: () => _openHostFiles((vault: vault, host: host)),
          ),
      if (connected != null)
        for (final (:vault, :snippet) in _snippetsFor(connected))
          PaletteItem(
            icon: Icons.code_rounded,
            title: snippet.name,
            detail: [
              ltr(linesOf(snippet.command).first),
              if (vault is SharedVault) vaultNameOf(t, vault),
            ].join('  ·  '),
            kind: t.paletteRunSnippet,
            target: PaletteTarget.snippet,
            run: () => _useSnippet(connected, RunHere(snippet)),
          ),
      if (_shells.length > 1)
        for (final shell in _shells)
          PaletteItem(
            icon: Icons.terminal_rounded,
            title: localShellName(t, shell),
            kind: t.localTerminal,
            run: () => _openLocal(shell),
          ),
      for (final (section, icon, label) in [
        (DeskSection.hosts, Icons.dns_outlined, t.hostsTitle),
        (DeskSection.keys, Icons.key_outlined, t.keysTitle),
        (DeskSection.identities, Icons.badge_outlined, t.identitiesTitle),
        (DeskSection.knownHosts, Icons.verified_user_outlined, t.knownHostsTitle),
        (DeskSection.forwards, Icons.swap_horiz_rounded, t.forwardsTitle),
        (DeskSection.snippets, Icons.code_rounded, t.snippetsTitle),
        (DeskSection.history, Icons.history_rounded, t.historyTitle),
      ])
        PaletteItem(
          icon: icon,
          title: label,
          kind: t.paletteSection,
          run: () =>
              isDesktopLayout(context) || section == DeskSection.hosts ? _showSection(section) : _pushSection(section),
        ),
      for (final category in SettingsCategory.values)
        if (category != SettingsCategory.shortcuts)
          PaletteItem(
            icon: settingsIcon(category),
            title: settingsTitle(t, category),
            kind: t.settingsTitle,
            run: () => _showSettings(category),
          ),
    ], quick: _quickItem);
  }

  List<(StripTab, _TabAction)> get _onlyInMenus {
    final current = _current;
    if (current == null) return const [];
    final workspace = _shownWorkspace;
    const hasCommand = {
      _TabAction.duplicate,
      _TabAction.reconnect,
      _TabAction.files,
      _TabAction.layout,
      _TabAction.close,
      _TabAction.saveChanges,
      _TabAction.saveTabs,
    };
    const ofTheTerminal = {_TabAction.addHost};
    return [
      for (final action in _tabActions(current))
        if (!hasCommand.contains(action) && action != _TabAction.rename) (current, action),
      if (workspace != null)
        for (final action in _tabActions(workspace))
          if (!hasCommand.contains(action) && !ofTheTerminal.contains(action)) (workspace, action),
    ];
  }

  List<_TabAction> _tabActions(StripTab tab) {
    final workspace = tab is SessionTab ? _workspaceOf(tab) : tab as WorkspaceTab;
    final isPane = tab is TerminalTab && workspace != null && isDesktopLayout(context);
    final others = isDesktopLayout(context) ? _strip.length : _tabs.length;
    return [
      if (tab is TerminalTab || tab is WorkspaceTab) _TabAction.rename,
      if (tab is TerminalTab && _canDuplicate(tab)) _TabAction.duplicate,
      if ((tab is TerminalTab || tab is WorkspaceTab) &&
          isDesktopLayout(context) &&
          (workspace?.panes.length ?? 1) < PaneNode.most)
        _TabAction.addHost,
      if (tab is TerminalTab || tab is FilesTab || tab is DatabasesTab) _TabAction.reconnect,
      if (tab is TerminalTab && tab.session.isSsh && tab.state == SessionState.connected) _TabAction.files,
      if (tab is TerminalTab && tab.session.isSsh && tab.state == SessionState.connected) _TabAction.databases,
      if (tab is FilesTab) _TabAction.terminal,
      if (tab is TerminalTab) _TabAction.logs,
      if (isPane || tab is WorkspaceTab) _TabAction.layout,
      if (isPane) _TabAction.takeOut,
      _TabAction.close,
      if (!isPane && others > 1) _TabAction.closeOthers,
      if (workspace == null && _terminals.any((tab) => _savableId(tab) != null)) _TabAction.saveTabs,
      if (!isPane && _changedSinceSaved.contains(workspace)) _TabAction.saveChanges,
      if (!isPane && workspace != null && _contentsOf(workspace) != null) _TabAction.saveAsNew,
    ];
  }

  (String, IconData, String) _describe(AppLocalizations t, _TabAction action, StripTab tab) => switch (action) {
    _TabAction.rename => ('tabRename', Icons.edit_outlined, tab is WorkspaceTab ? t.renameWorkspace : t.renameTab),
    _TabAction.duplicate => ('tabDuplicate', Icons.control_point_duplicate_rounded, t.duplicateAction),
    _TabAction.addHost => ('tabAddHost', Icons.add_to_queue_rounded, t.addHostBeside),
    _TabAction.reconnect => ('tabReconnect', Icons.refresh_rounded, t.reconnect),
    _TabAction.files => ('tabFiles', Icons.folder_open_rounded, t.openFiles),
    _TabAction.databases => ('tabDatabases', Icons.storage_rounded, t.databasesTitle),
    _TabAction.terminal => ('tabTerminal', Icons.terminal_rounded, t.openTerminal),
    _TabAction.logs => ('tabLogs', Icons.article_outlined, t.logsTitle),
    _TabAction.find => ('sessionFind', Icons.search_rounded, t.searchTerminal),
    _TabAction.clear => ('sessionClear', Icons.cleaning_services_outlined, t.clearTerminal),
    _TabAction.appearance => ('sessionAppearance', Icons.palette_outlined, t.terminalSettingsTitle),
    _TabAction.commands => ('openCommands', Icons.history_rounded, t.commandsTitle),
    _TabAction.usage => ('openUsage', Icons.monitor_heart_outlined, t.usageTitle),
    _TabAction.broadcast => ('broadcast', Icons.cell_tower_outlined, t.broadcastInput),
    _TabAction.newConnection => ('sessionNew', Icons.add_rounded, t.newConnection),
    _TabAction.takeOut => ('tabTakeOut', Icons.open_in_new_rounded, t.removeFromSplit),
    _TabAction.layout =>
      _workspaceOf(_shownIn(tab))?.focusMode ?? false
          ? ('tabSplit', Icons.vertical_split_outlined, t.splitView)
          : ('tabFocus', Icons.open_in_full_rounded, t.focusView),
    _TabAction.close => ('tabClose', Icons.close_rounded, t.closeSession),
    _TabAction.closeOthers => ('tabCloseOthers', Icons.clear_all_rounded, t.closeOtherTabs),
    _TabAction.saveChanges => (
      'tabSaveChanges',
      Icons.save_outlined,
      t.saveWorkspaceTo(_workspaceOf(_shownIn(tab))?.name ?? ''),
    ),
    _TabAction.saveAsNew => ('tabSaveAsNew', Icons.dashboard_customize_outlined, t.saveAsNewWorkspace),
    _TabAction.saveTabs => ('tabSaveWorkspace', Icons.dashboard_outlined, t.saveWorkspace),
  };

  List<PopupMenuEntry<_TabAction>> _menuOf(BuildContext context, List<_TabAction> actions, StripTab tab) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return [
      for (final action in actions)
        if (_describe(t, action, tab) case (final key, final icon, final label))
          PopupMenuItem(
            key: ValueKey(key),
            value: action,
            child: isDesktopLayout(context)
                ? Row(
                    children: [
                      Icon(
                        icon,
                        size: 20,
                        color: action == _TabAction.broadcast && _broadcast.isNotEmpty ? c.danger : c.muted,
                      ),
                      const SizedBox(width: 14),
                      Flexible(child: Text(label)),
                    ],
                  )
                : MenuLabel(icon, label, danger: action == _TabAction.broadcast && _broadcast.isNotEmpty),
          ),
    ];
  }

  Future<void> _tabMenu(StripTab tab, Offset at) async {
    final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
    final items = _menuOf(context, _tabActions(tab), tab);
    final action = isDesktopLayout(context)
        ? await showMenu<_TabAction>(
            context: context,
            position: RelativeRect.fromRect(at & const Size(1, 1), Offset.zero & overlay.size),
            items: items,
          )
        : await showActionSheet<_TabAction>(context, items);
    if (action != null && mounted) await _act(action, tab);
  }

  Future<void> _act(_TabAction action, StripTab tab) async {
    switch (action) {
      case _TabAction.rename:
        await _rename(tab);
      case _TabAction.duplicate:
        await _duplicate(tab as TerminalTab);
      case _TabAction.addHost:
        await _addHostBeside(_shownIn(tab) as TerminalTab);
      case _TabAction.reconnect:
        await _reconnect(tab as SessionTab);
      case _TabAction.files:
        _openFilesOf((tab as TerminalTab).session);
      case _TabAction.databases:
        _openDatabases((tab as TerminalTab).session);
      case _TabAction.terminal:
        await _openTerminalOf(tab as FilesTab);
      case _TabAction.logs:
        _showLogs(tab as TerminalTab);
      case _TabAction.find:
        (tab as TerminalTab).session.panel?.run(AppCommand.find);
      case _TabAction.clear:
        (tab as TerminalTab).session.panel?.run(AppCommand.clear);
      case _TabAction.appearance:
        _showAppearance((tab as TerminalTab).session);
      case _TabAction.commands:
        await _showCommands((tab as TerminalTab).session);
      case _TabAction.usage:
        final session = (tab as TerminalTab).session;
        await showServerUsage(
          context,
          session,
          onContainer: (container, view) => _openContainer(session, container, view),
          onDatabase: (container) => _openDatabases(session, container: container),
          onFiles: (folder) => _openFolderOf(session, folder),
        );
      case _TabAction.broadcast:
        await _chooseBroadcast(tab as TerminalTab);
      case _TabAction.newConnection:
        _newConnection();
      case _TabAction.takeOut:
        _takeOut(tab as TerminalTab);
      case _TabAction.layout:
        _toggleLayout(_shownIn(tab) as TerminalTab);
      case _TabAction.close:
        await _close(_sessionsIn(tab));
      case _TabAction.closeOthers:
        await _close([
          for (final other in _tabs)
            if (!_sessionsIn(tab).contains(other)) other,
        ]);
      case _TabAction.saveChanges:
        await _saveWorkspace(tab is WorkspaceTab ? tab : _workspaceOf(tab as SessionTab)!);
      case _TabAction.saveAsNew:
        await _saveWorkspace(tab is WorkspaceTab ? tab : _workspaceOf(tab as SessionTab)!, asNew: true);
      case _TabAction.saveTabs:
        await _saveTabs();
    }
  }

  WorkspaceTab? get _shownWorkspace => isDesktopLayout(context) ? _workspaceOf(_current) : null;

  List<SessionTab> get _visible => !widget.vault.isUnlocked
      ? const []
      : switch (_shownWorkspace) {
          WorkspaceTab(focusMode: false, :final panes) => panes,
          _ => [?_current],
        };

  Widget _dropSides(TerminalTab target) => Positioned.fill(
    child: PaneDropSides(
      accepts: (dragged) => _acceptsBeside(target, dragged),
      onDrop: (dragged, side) => _dropBeside(target, side, dragged),
    ),
  );

  Widget _pane(WorkspaceTab workspace, TerminalTab tab) {
    final c = context.colors;
    final active = tab == _current;
    final receiving = _broadcast.contains(tab);
    final number = _tabs.indexOf(tab);
    return Container(
      key: ValueKey('pane-$number'),
      foregroundDecoration: BoxDecoration(
        border: Border.all(
          color: receiving
              ? c.danger
              : active
              ? c.brand
              : c.line,
          width: receiving || active ? 2 : 1,
        ),
      ),
      child: Column(
        children: [
          PaneHeader(
            tab: tab,
            number: number,
            active: active,
            large: workspace.focusMode,
            receives: workspace.panes.any(_broadcast.contains) ? receiving : null,
            onSelect: () => _select(tab),
            onReceives: (on) => _setTyping(tab, on: on),
            onLarge: () => _toggleLayout(tab),
            onTakeOut: () => _takeOut(tab),
            onMenu: (at) => _tabMenu(tab, at),
            onClose: () => _close([tab]),
          ),
          Expanded(
            child: Listener(
              onPointerDown: active ? null : (_) => _select(tab),
              child: Stack(
                children: [
                  Positioned.fill(child: _panel(tab)),
                  _dropSides(tab),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _workspaceView(WorkspaceTab workspace) => !workspace.focusMode
      ? PaneTreeView(
          root: workspace.root,
          paneBuilder: (tab) => _pane(workspace, tab),
          onResized: () => setState(() {}),
        )
      : Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: _pane(workspace, workspace.active)),
            PaneList(
              tabs: workspace.panes,
              current: _current,
              receiving: workspace.panes.toSet().intersection(_broadcast),
              onSelect: _select,
              onReceives: (tab, on) => _setTyping(tab, on: on),
              onMenu: _tabMenu,
            ),
          ],
        );

  Widget _panel(SessionTab tab) => KeyedSubtree(
    key: tab.panelKey,
    child: KeepSize(
      shown: tab is! TerminalTab || _visible.contains(tab),
      child: switch (tab) {
        FilesTab() => _filesPanel(tab),
        DatabasesTab() => DatabasesPage(key: tab.page, databases: tab.databases, onClose: _mayCloseDatabase),
        LogTab() => _logPanel(tab),
        TerminalTab() => DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            border: _broadcast.contains(tab) && _shownWorkspace == null
                ? Border.all(color: context.colors.danger, width: 2)
                : null,
          ),
          child: _terminalPanel(tab),
        ),
      },
    ),
  );

  Widget _logPanel(LogTab tab) =>
      deskSectionTheme(context, LogPages(navigator: tab.navigator, first: tab.page(() => _close([tab]))));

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

  List<String> _savedCommandsOf(TerminalSession session) {
    final hostRef = widget.vault.refNow(session.target.hostId);
    return hostRef == null || session.container != null || widget.vault.placeOf(hostRef) == null || !_commands.isOn
        ? const []
        : [for (final ran in _commands.commands(hostId: hostRef)) ran.command];
  }

  Widget _terminalPanel(TerminalTab tab) {
    final session = tab.session;
    final terminal = Focus(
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
        onClose: isDesktopLayout(context) ? null : () => _close([tab]),
        onSignInAgain: session.container == null && _maySignInAgain(session)
            ? () => _reconnectTo(tab, _signInAgain(session))
            : null,
        onEditHost: session.container != null || failedHostOf(widget.vault, session) == null
            ? null
            : () => _editFailedHost(tab),
        onPlainSsh: () {
          tab.withoutMosh = true;
          _reconnect(tab);
        },
        theme: sessionTheme(widget.vault, session).theme,
        fontSize: sessionFontSize(widget.vault, session),
        snippets: [for (final place in _snippetsFor(session)) place.snippet],
        identities: _vaultOf(session.target)?.identities ?? const [],
        mayShowPasswords: widget.vault.vaultWith(session.target.sharedVault)?.takesChanges ?? false,
        options: TerminalOptions.of(_prefs, font: sessionFont(widget.vault, session)),
        savedCommands: () => _savedCommandsOf(session),
        isAppShortcut: _takesKey,
        shortcuts: _shortcuts,
        onSnippets: () => _runSnippet(session),
        onHistory: () => _showCommands(session),
        onUsage: () {
          _select(tab);
          _showSide(SidePanelView.usage);
        },
        onAppearance: () => _showAppearance(session),
        onKeypad: isDesktopLayout(context) && _sidePanelFits ? () => _showSide(SidePanelView.keypad) : null,
        onAttach: session.isSsh ? () => _attachments.choose(session) : null,
        onPasteFiles: clipboardFilesSupported && session.container == null ? () => _attachments.paste(session) : null,
      ),
    );
    final panel = ConflictAsker(
      center: TransferCenter.instance,
      about: (transfer) => _attachments.belongsTo(session, transfer),
      child: terminal,
    );
    if (!_dropSupported || session.container != null) return panel;
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return DropTarget(
      enable: _onTop && _visible.contains(tab),
      onDragEntered: (_) => setState(() => _dragOver = tab),
      onDragExited: (_) => setState(() => _dragOver = null),
      onDragDone: (detail) {
        setState(() => _dragOver = null);
        _select(tab);
        tab.focus.requestFocus();
        _attachments.drop(session, [for (final file in detail.files) file.path]);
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
    final workspace = _shownWorkspace;
    final shown = workspace == null ? const <SessionTab>[] : _visible;
    return Stack(
      children: [
        Positioned.fill(
          child: IndexedStack(
            sizing: StackFit.expand,
            index: workspace != null
                ? null
                : current == null
                ? 0
                : _tabs.indexOf(current) + 1,
            children: [
              Arrival(of: current == null ? _section : null, child: home),
              for (final tab in _tabs) shown.contains(tab) ? const SizedBox.shrink() : _panel(tab),
            ],
          ),
        ),
        if (workspace != null && shown.isNotEmpty)
          Positioned.fill(child: _workspaceView(workspace))
        else if (current is TerminalTab && isDesktopLayout(context))
          _dropSides(current),
      ],
    );
  }

  void _noteUse() {
    final open = _tabs;
    _lastUsed.removeWhere((tab) => tab == _current || !open.contains(tab));
    if (_current case final tab?) _lastUsed.add(tab);
  }

  void _settle(Duration _) {
    if (!mounted) return;
    _noteUse();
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
            tabs: _strip,
            current: _placeOf(current),
            unsaved: _changedSinceSaved,
            onSaveChanges: _saveWorkspace,
            onSelect: (tab) => _select(_shownIn(tab)),
            onClose: (tab) => _close(_sessionsIn(tab)),
            onRename: _rename,
            onMenu: _tabMenu,
            onMove: _move,
            canGroup: (dragged, onto) =>
                _shownIn(onto) is TerminalTab &&
                _acceptsBeside(_shownIn(onto) as TerminalTab, dragged) &&
                !_isIn(onto, dragged),
            onGroup: (dragged, onto) {
              final beside = _shownIn(onto) as TerminalTab;
              _dropBeside(beside, _roomierSide(beside), dragged);
            },
            onNew: _newConnection,
            onAll: _openSwitcher,
            takesFiles: _dropSupported && _onTop,
          ),
        ),
        if (current is TerminalTab)
          ListenableBuilder(listenable: current.changes, builder: (context, _) => _desktopActions(current)),
        if (_tabsInTitleBar)
          Container(
            width: WindowFrame.buttonsWidth(context),
            height: tabBarHeight,
            decoration: BoxDecoration(
              color: context.colors.tabBand,
              border: Border(bottom: BorderSide(color: context.colors.cardLine)),
            ),
          ),
      ],
    );
  }

  Widget _desktopActions(TerminalTab tab) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final session = tab.session;
    final connected = tab.state == SessionState.connected;
    final workspace = _workspaceOf(tab);
    final typing = _broadcast.contains(tab);
    if (!connected && !typing && workspace == null && _newestAloneBesides(tab) == null) return const SizedBox.shrink();
    final labelled = _tabBarWidth >= _labelledActionsMinWidth;
    final crowded = _tabBarWidth < _everyActionMinWidth;
    Widget action(String key, IconData icon, String label, VoidCallback onPressed) => Padding(
      padding: const EdgeInsetsDirectional.only(start: 8),
      child: TitleBarControl(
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
      ),
    );
    return Container(
      height: tabBarHeight,
      padding: const EdgeInsetsDirectional.only(end: 8),
      decoration: BoxDecoration(
        color: c.tabBand,
        border: Border(bottom: BorderSide(color: c.cardLine)),
      ),
      child: Row(
        children: [
          if (workspace != null || _newestAloneBesides(tab) != null)
            TitleBarControl(
              child: IconButton(
                key: const ValueKey('splitView'),
                tooltip: workspace == null || workspace.focusMode ? t.splitView : t.focusView,
                isSelected: workspace != null && !workspace.focusMode,
                icon: const Icon(Icons.vertical_split_outlined),
                selectedIcon: const Icon(Icons.vertical_split),
                onPressed: () => _toggleLayout(tab),
              ),
            ),
          if (!crowded && workspace != null && workspace.panes.length < PaneNode.most)
            TitleBarControl(
              child: IconButton(
                key: const ValueKey('addHostBeside'),
                tooltip: t.addHostBeside,
                icon: const Icon(Icons.add_to_queue_rounded),
                onPressed: () => _addHostBeside(tab),
              ),
            ),
          if (workspace != null || typing)
            TitleBarControl(
              child: IconButton(
                key: const ValueKey('broadcast'),
                tooltip: typing ? t.broadcastOn(_broadcast.length) : t.broadcastInput,
                isSelected: workspace?.panes.any(_broadcast.contains) ?? typing,
                icon: const Icon(Icons.cell_tower_outlined),
                selectedIcon: Icon(Icons.cell_tower, color: c.danger),
                onPressed: () =>
                    workspace == null ? setState(() => _typeTogether(const {})) : _toggleBroadcast(workspace),
              ),
            ),
          if (typing && !crowded)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 4),
              child: Text(
                t.broadcastOn(_broadcast.length),
                style: TextStyle(color: c.danger, fontWeight: FontWeight.w700, fontSize: 13),
              ),
            ),
          if (!crowded && workspace != null && _isUnsaved(workspace))
            TitleBarControl(
              child: IconButton(
                key: const ValueKey('saveWorkspace'),
                tooltip: _savedOf(workspace) == null ? t.saveAsNewWorkspace : t.saveWorkspaceTo(workspace.name ?? ''),
                icon: const Icon(Icons.save_outlined),
                onPressed: () => _saveWorkspace(workspace),
              ),
            ),
          if (connected) ...[
            action('openSnippetPicker', Icons.code_rounded, t.snippetsTitle, () => _showSide(SidePanelView.snippets)),
            action('openCommands', Icons.history_rounded, t.commandsTitle, () => _showSide(SidePanelView.commands)),
            if (session.isSsh && !(crowded && workspace != null))
              action('openFiles', Icons.folder_open_rounded, t.filesTitle, () => _openFilesOf(session)),
          ],
        ],
      ),
    );
  }

  DeskSection get _deskSection => _section == DeskSection.connections ? DeskSection.hosts : _section;

  DesktopSidebar _sidebar(BuildContext context, {required bool collapsed, VoidCallback? first}) {
    VoidCallback after(VoidCallback act) => () {
      first?.call();
      act();
    };
    return DesktopSidebar(
      section: _deskSection,
      sectionShown: _current == null,
      onSection: (section) {
        first?.call();
        _showSection(section);
      },
      onLock: after(widget.vault.lock),
      sync: widget.sync,
      onSync: after(() => _showSettings(SettingsCategory.account)),
      onToggleLocale: after(widget.onToggleLocale),
      onToggleTheme: after(widget.onToggleTheme),
      onShortcuts: after(() => _showSettings(SettingsCategory.shortcuts)),
      onFind: after(_openPalette),
      findKeys: _keysOf(AppCommand.commandPalette),
      otherLanguageName: _otherLanguageName(context),
      collapsed: collapsed,
      onToggle: first ?? _toggleSidebar,
      toggleKeys: _keysOf(AppCommand.toggleSidebar),
    );
  }

  Widget _desktop() {
    final c = context.colors;
    final corner = context.shape.contentCorner;
    final rounded = corner > 0 && _current == null;
    final sidebarOnLeft = Directionality.of(context) == TextDirection.ltr;
    final framed = WindowFrame.isAround(context);
    return StatusBarStyle(
      over: c.desk,
      child: Scaffold(
        body: Row(
          children: [
            _sidebar(context, collapsed: _sidebarCollapsed),
            Expanded(
              child: Column(
                children: [
                  ColoredBox(
                    color: c.desk,
                    child: SizedBox(width: double.infinity, height: framed ? 0 : MediaQuery.paddingOf(context).top),
                  ),
                  Expanded(
                    child: ColoredBox(
                      color: _tabs.isNotEmpty
                          ? c.tabBand
                          : rounded
                          ? c.desk
                          : c.page,
                      child: MediaQuery.removePadding(
                        context: context,
                        removeTop: true,
                        removeLeft: sidebarOnLeft,
                        removeRight: !sidebarOnLeft,
                        child: SafeArea(
                          child: ColoredBox(
                            color: rounded ? c.desk : c.page,
                            child: Column(
                              children: [
                                if (_tabs.isNotEmpty) ...[
                                  if (framed && !_tabsInTitleBar)
                                    Container(height: WindowFrame.titleBarHeight, color: c.tabBand),
                                  _desktopBar(),
                                ],
                                Expanded(
                                  key: const ValueKey('content'),
                                  child: ClipRRect(
                                    borderRadius: BorderRadiusDirectional.only(
                                      topStart: Radius.circular(rounded ? corner : 0),
                                    ),
                                    child: ColoredBox(
                                      color: c.page,
                                      child: Padding(
                                        padding: EdgeInsets.only(
                                          top: framed && _tabs.isEmpty ? WindowFrame.titleBarHeight : 0,
                                        ),
                                        child: _besideSidePanel(_content(_sections(_deskSection))),
                                      ),
                                    ),
                                  ),
                                ),
                                if (_current is! FilesTab) TransferStrip(center: TransferCenter.instance),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sections(DeskSection section) {
    Widget page(DeskSection section) => deskSectionTheme(context, _sectionPage(section));
    final inSettings = section == DeskSection.settings;
    return IndexedStack(
      sizing: StackFit.expand,
      index: inSettings ? 1 : 0,
      children: [
        inSettings ? const SizedBox.shrink() : KeyedSubtree(key: ValueKey(section), child: page(section)),
        inSettings || _hasUnsavedSettings ? page(DeskSection.settings) : const SizedBox.shrink(),
      ],
    );
  }

  bool get _hasUnsavedSettings => _settingsPage.currentState?.hasUnsavedChanges ?? false;

  Widget _besideSidePanel(Widget content) => LayoutBuilder(
    builder: (context, box) {
      final (current, view) = (_current, _side);
      final open = current is TerminalTab && view != null;
      final beside = open && _sidePanelFits;
      final room = beside ? box.maxWidth - _narrowestTerminal : box.maxWidth - DesktopSidebar.railWidth;
      final width = min(_draggedSideWidth ?? widget.settings.value.sidePanelWidth, room);
      return Stack(
        children: [
          Positioned.fill(
            child: Padding(
              padding: EdgeInsetsDirectional.only(end: beside ? width : 0),
              child: content,
            ),
          ),
          if (open)
            PositionedDirectional(
              top: 0,
              bottom: 0,
              end: 0,
              width: width,
              child: _sidePanel(current.session, view, width, room: room, over: !beside),
            ),
        ],
      );
    },
  );

  Widget _sidePanel(
    TerminalSession session,
    SidePanelView view,
    double width, {
    required double room,
    required bool over,
  }) => TerminalSidePanel(
    vault: widget.vault,
    store: _commands,
    session: session,
    view: view,
    over: over,
    hasKeypad: widget.showKeyBar,
    logs: widget.settings.value.sessionLogs || view == SidePanelView.logs
        ? _logsOf(widget.vault.placeOf(session.target.hostId))
        : null,
    onView: (view) => setState(() => _side = view),
    onSnippet: (choice) => _useSnippet(session, choice),
    onContainer: (container, view) => _openContainer(session, container, view),
    onDatabase: (container) => _openDatabases(session, container: container),
    onFiles: (folder) => _openFolderOf(session, folder),
    onKeyBar: widget.showKeyBar ? _editKeyBar : null,
    onClose: () => setState(() => _side = null),
    onResize: (delta) => setState(
      () => _draggedSideWidth = (min(_draggedSideWidth ?? width, room) - delta).clamp(
        DeviceSettings.narrowestSidePanel,
        DeviceSettings.widestSidePanel,
      ),
    ),
    onResized: () => _keepSideWidth(_draggedSideWidth),
    onUsualWidth: () => _keepSideWidth(DeviceSettings.usualSidePanelWidth),
  );

  void _keepSideWidth(double? width) {
    setState(() => _draggedSideWidth = null);
    if (width != null) widget.settings.update(widget.settings.value.copyWith(sidePanelWidth: width)).ignore();
  }

  Widget _sectionPage(DeskSection section) => switch (section) {
    DeskSection.hosts || DeskSection.connections => HostsPage(
      vault: widget.vault,
      onConnect: _open,
      desktop: isDesktopLayout(context),
      onFiles: _openHostFiles,
      onLogs: _openLogsOf,
      onOpenWorkspace: _openWorkspace,
      settings: widget.settings,
      onConnectAll: (hosts) => _openTogether(hosts, _targetOf, sideBySide: false),
      onOpenSideBySide: _openSideBySide,
      onQuickFiles: _openTargetFiles,
      connected: _connectedHosts,
      notice: switch (widget.sync.teams) {
        final teams? => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            EndedAccessNotice(teams: teams),
            TeamAttentionLine(
              teams: teams,
              onOpen: (team) => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => TeamPage(teams: teams, teamId: team.id),
                ),
              ),
            ),
          ],
        ),
        null => null,
      },
    ),
    DeskSection.keys => KeysPage(vault: widget.vault, connect: _connectFor, check: _keyOpens),
    DeskSection.identities => IdentitiesPage(vault: widget.vault),
    DeskSection.knownHosts => KnownHostsPage(vault: widget.vault),
    DeskSection.forwards => PortForwardsPage(
      vault: widget.vault,
      settings: widget.settings,
      manager: _forwards,
      connect: _connectRule,
    ),
    DeskSection.snippets => SnippetsPage(vault: widget.vault, onRun: _runOnHosts),
    DeskSection.history => HistoryPage(
      vault: widget.vault,
      onReconnect: _connectHost,
      onFiles: _openHostFiles,
      logs: widget.logs,
      settings: widget.settings,
    ),
    DeskSection.settings => SettingsPage(
      key: _settingsPage,
      vault: widget.vault,
      settings: widget.settings,
      sync: widget.sync,
      biometrics: widget.biometrics,
      commands: _commands,
      logs: widget.logs,
      closing: (openWork: _openWork, windDown: _windDown, leave: _leaveApp),
    ),
  };

  void _pushSection(DeskSection section) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => _sectionPage(section)));

  void _openPhoneMenu() => showSidebarOver(
    context,
    (menu) => PhoneMenu(
      onSection: (section) {
        Navigator.pop(menu);
        _pushSection(section);
      },
    ),
  );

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
            child: Builder(
              builder: (body) => MediaQuery.removePadding(
                context: body,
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
          ),
        ],
      ),
      bottomNavigationBar: current == null ? _phoneNavigation() : null,
    );
  }

  Widget _phoneHome() {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final hosts = Scaffold(
      appBar: largeTitleBar(
        context,
        t.hostsTitle,
        leading: IconButton(
          key: const ValueKey('openMenu'),
          tooltip: MaterialLocalizations.of(context).openAppDrawerTooltip,
          icon: const Icon(Icons.menu_rounded),
          onPressed: _openPhoneMenu,
        ),
        actions: [
          IconButton(
            key: const ValueKey('lockVault'),
            tooltip: t.lockNow,
            color: c.deskMuted,
            icon: const Icon(Icons.lock_outline),
            onPressed: widget.vault.lock,
          ),
          SyncStatusButton(
            services: widget.sync,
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
      index: switch (place) {
        DeskSection.connections => 1,
        DeskSection.settings => 2,
        _ => 0,
      },
      children: [
        hosts,
        switch (place) {
          DeskSection.connections => Scaffold(
            appBar: largeTitleBar(context, t.sessionsTitle),
            body: ConnectionsPage(
              vault: widget.vault,
              tabs: [..._tabs],
              forwards: _forwards,
              connectRule: _connectRule,
              transferring: () => _transferringBesides(_tabs),
              onSelect: _select,
              onClose: (tab) => _close([tab]),
              onMenu: _tabMenu,
              onNew: _newConnection,
              onOpenForwards: () => _pushSection(DeskSection.forwards),
            ),
          ),
          _ => const SizedBox.shrink(),
        },
        if (place == DeskSection.settings || _hasUnsavedSettings) _sectionPage(DeskSection.settings),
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
        selectedIndex: _phonePlaces.indexOf(_phonePlace),
        onDestinationSelected: (i) => _showSection(_phonePlaces[i]),
        destinations: [
          NavigationDestination(
            key: const ValueKey('placeHosts'),
            icon: const Icon(Icons.dns_outlined),
            selectedIcon: const Icon(Icons.dns_rounded),
            label: t.hostsTitle,
          ),
          NavigationDestination(
            key: const ValueKey('placeConnections'),
            icon: _connectionsBadge(const Icon(Icons.terminal_rounded)),
            selectedIcon: _connectionsBadge(const Icon(Icons.terminal_rounded)),
            label: t.sessionsTitle,
          ),
          NavigationDestination(
            key: const ValueKey('placeSettings'),
            icon: const Icon(Icons.settings_outlined),
            selectedIcon: const Icon(Icons.settings_rounded),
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
    final bar = SessionBar(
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
        onMenu: _tabMenu,
        onNew: _newConnection,
      ),
      onSwipe: _swipe,
      actions: [
        if (_broadcast.contains(tab))
          IconButton(
            key: const ValueKey('broadcastOff'),
            tooltip: t.broadcastOn(_broadcast.length),
            icon: Builder(builder: (context) => Icon(Icons.cell_tower, color: context.colors.danger)),
            onPressed: () => setState(() => _typeTogether(const {})),
          ),
        ListenableBuilder(
          listenable: tab.changes,
          builder: (context, _) => Row(mainAxisSize: MainAxisSize.min, children: _phoneActions(context, tab)),
        ),
      ],
    );
    return tab is TerminalTab
        ? InTerminalColors(theme: sessionTheme(widget.vault, tab.session).theme, child: bar)
        : bar;
  }

  List<Widget> _phoneActions(BuildContext context, SessionTab tab) {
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
      ActionMenuButton<_TabAction>(
        key: const ValueKey('sessionMenu'),
        tooltip: t.moreActions,
        iconColor: c.deskMuted,
        position: PopupMenuPosition.under,
        onSelected: (action) => _act(action, tab),
        itemBuilder: (context) => _menuOf(context, [
          if (tab is TerminalTab && widget.showKeyBar) ...[_TabAction.find, _TabAction.clear, _TabAction.appearance],
          if (tab is TerminalTab && connected) _TabAction.commands,
          if (tab is TerminalTab && tab.session.usage != null) _TabAction.usage,
          if (tab is TerminalTab && _terminals.length > 1) _TabAction.broadcast,
          _TabAction.newConnection,
          ..._tabActions(tab).where((action) => action != _TabAction.files && action != _TabAction.terminal),
        ], tab),
      ),
      IconButton(
        key: const ValueKey('sessionClose'),
        tooltip: t.closeSession,
        icon: const Icon(Icons.close_rounded),
        onPressed: () => _close([tab]),
      ),
    ];
  }

  Future<void> _goBack() async {
    final current = _current;
    if (current == null) return _showSection(DeskSection.hosts);
    if (current is LogTab && (await current.navigator.currentState?.maybePop() ?? false)) return;
    if (!mounted || current != _current) return;
    if (current is FilesTab && (current.page.currentState?.stepsBack ?? false)) return;
    if (current is DatabasesTab && (await current.page.currentState?.stepBack() ?? false)) return;
    if (!mounted || current != _current) return;
    if (current is TerminalTab && _side != null && isDesktopLayout(context)) return setState(() => _side = null);
    _select(null);
  }

  @override
  Widget build(BuildContext context) {
    _onTop = ModalRoute.isCurrentOf(context) ?? true;
    WidgetsBinding.instance.addPostFrameCallback(_settle);
    final atHome = _current == null && _section == DeskSection.hosts;
    return PopScope(
      canPop: atHome || !widget.vault.isUnlocked,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _goBack();
      },
      child: LogTabs(open: _openLogTab, child: isDesktopLayout(context) ? _desktop() : _phone()),
    );
  }

  String _otherLanguageName(BuildContext context) {
    final other = Localizations.localeOf(context).languageCode == 'he' ? const Locale('en') : const Locale('he');
    return lookupAppLocalizations(other).nativeLanguageName;
  }
}
