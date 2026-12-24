import 'dart:async';
import 'dart:io';
import 'dart:math' show sqrt;
import 'dart:ui' show AppExitResponse;

import 'package:dartssh2/dartssh2.dart' show SSHClient;
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/gestures.dart' show kMiddleMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';
import '../logo.dart';
import '../platform/background_connections.dart';
import '../settings/device_settings.dart';
import '../ssh/file_browser.dart';
import '../ssh/history_recorder.dart';
import '../ssh/known_hosts.dart';
import '../ssh/port_forwarding.dart';
import '../ssh/ssh_connector.dart';
import '../ssh/terminal_session.dart';
import '../terminal/session_log.dart';
import '../terminal/terminal_options.dart';
import '../terminal/terminal_themes.dart';
import '../theme.dart';
import '../vault/biometric_unlock.dart';
import '../vault/command_store.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import '../vault/when_unlocked.dart';
import 'account_page.dart';
import 'command_history.dart';
import 'command_palette.dart';
import 'desktop_sidebar.dart';
import 'pane_grid.dart';
import 'drop_files.dart';
import 'files_page.dart';
import 'history_page.dart';
import 'host_avatar.dart';
import 'identities_page.dart';
import 'keys_page.dart';
import 'known_hosts_page.dart';
import 'login_prompt_dialog.dart';
import 'host_key_dialog.dart';
import 'port_forwards_page.dart';
import 'server_picker.dart';
import 'edit_failed_host.dart';
import 'sign_in_form.dart';
import 'snippets_page.dart';
import 'settings_page.dart';
import 'hosts_page.dart';
import 'terminal_panel.dart';
import 'terminal_side_panel.dart';

/// The main screen: saved hosts, and open SSH sessions in tabs. Terminals
/// stay alive while another tab is shown.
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
  });

  final Vault vault;
  final SshConnector connector;
  final SyncServices sync;
  final DeviceSettingsStore settings;
  final BiometricUnlock? biometrics;
  final bool showKeyBar;
  final VoidCallback onToggleLocale;
  final VoidCallback onToggleTheme;

  @override
  State<SessionsPage> createState() => _SessionsPageState();
}

/// An open tab: a terminal, or the files of a server.
sealed class _Tab {
  Listenable get changes;
  void dispose();
}

final class _TermTab extends _Tab {
  _TermTab(this.session);
  final TerminalSession session;

  @override
  Listenable get changes => session;

  @override
  void dispose() => session.dispose();
}

final class _FilesTab extends _Tab {
  _FilesTab(this.browser, this.title);
  final FileBrowser browser;

  /// Who and where: user@host.
  final String title;

  @override
  Listenable get changes => browser;

  /// The files page owns its browser and closes it with itself.
  @override
  void dispose() {}
}

class _SessionsPageState extends State<SessionsPage> {
  final _tabs = <_Tab>[];

  /// The terminal in tab [i]; null for a files tab.
  TerminalSession? _term(int i) => switch (_tabs[i]) {
    _TermTab(:final session) => session,
    _FilesTab() => null,
  };

  /// -1 is the hosts tab, or on the desktop the chosen section.
  int _selected = -1;

  /// What is typed in one terminal goes to every open terminal.
  bool _broadcast = false;

  /// Points each terminal's typing at the others while broadcasting; with
  /// fewer than two terminals there is no one to send to, and it turns off.
  void _wireBroadcast() {
    final terms = [for (var i = 0; i < _tabs.length; i++) _term(i)].nonNulls.toList();
    if (terms.length < 2) _broadcast = false;
    for (final session in terms) {
      session.onTyped = _broadcast
          ? (data) {
              for (final other in terms) {
                if (other != session) other.receive(data);
              }
            }
          : null;
    }
  }

  /// The desktop layout's section, shown when no session is.
  DeskSection _section = DeskSection.hosts;

  /// The section's page, in place of the hosts list.
  Widget _sectionPage() => switch (_section) {
    DeskSection.hosts => _hostsPage(desktop: true),
    DeskSection.keys => KeysPage(vault: widget.vault, connect: _connectFor, check: _keyOpens),
    DeskSection.identities => IdentitiesPage(vault: widget.vault),
    DeskSection.knownHosts => KnownHostsPage(vault: widget.vault),
    DeskSection.forwards => PortForwardsPage(vault: widget.vault, manager: _forwards, connect: _connectRule),
    DeskSection.snippets => SnippetsPage(vault: widget.vault, onRun: _runOnHosts),
    DeskSection.history => HistoryPage(
      vault: widget.vault,
      onReconnect: (host) async {
        final target = await connectionTargetFor(context, widget.vault, host);
        if (target != null) _open(target);
      },
    ),
    DeskSection.settings => SettingsPage(
      vault: widget.vault,
      settings: widget.settings,
      sync: widget.sync,
      biometrics: widget.biometrics,
    ),
  };

  Widget _hostsPage({required bool desktop}) => HostsPage(
    vault: widget.vault,
    onConnect: _open,
    // On the desktop, the sidebar has these.
    onOpenForwards: desktop ? null : _openForwards,
    desktop: desktop,
    connectHost: _connectFor,
    checkKey: _keyOpens,
    onRunSnippet: _runOnHosts,
    searchFocus: _hostSearch,
    onFiles: _showFiles,
  );

  /// The terminals the split view shows, in their places: the ones the
  /// user put there (the button, or a tab dropped on a terminal), not every
  /// one open. A new connection does not join it.
  final _split = <_Tab>[];

  /// The split view is on: it shows while a terminal in it is selected.
  bool _grid = false;

  static const _splitMinWidth = 840.0;
  static const _maxPanes = 16;

  /// The split view's terminals as tab indexes, in their places.
  List<int> get _gridTabs => [
    for (final tab in _split)
      if (_tabs.indexOf(tab) case final i when i >= 0 && _term(i) != null) i,
  ];

  /// The grid shows while a terminal in it is selected and another is in
  /// it too; any other tab is shown alone.
  bool get _splitShown => _grid && _selected >= 0 && _gridTabs.contains(_selected) && _gridTabs.length > 1;

  /// Port forwarding rules that run, for as long as the app does.
  final _forwards = ForwardManager();

  final _background = BackgroundConnections();

  late final _commands = CommandStore(widget.vault);
  late final _saveCommands = AppLifecycleListener(
    onHide: () => _commands.save().ignore(),
    onExitRequested: () async {
      await _commands.save();
      return AppExitResponse.exit;
    },
  );

  /// What stands beside the terminal on the desktop; null when nothing does.
  SidePanelView? _side;

  void _showSide(SidePanelView view) => setState(() => _side = _side == view ? null : view);

  /// Tells the system what stays open, so it keeps the app running while
  /// another one is in front.
  void _reportConnections() {
    if (_reporting) return;
    _reporting = true;
    scheduleMicrotask(() {
      _reporting = false;
      _reportConnectionsNow();
    });
  }

  bool _reporting = false;

  void _reportConnectionsNow() {
    if (!mounted) return;
    _background
        .update(
          AppLocalizations.of(context),
          sessions: [
            for (final tab in _tabs)
              if (tab case _TermTab(:final session) when session.state != SessionState.closed || session.reconnecting)
                session.displayName,
          ],
          forwards: _forwards.running,
        )
        .ignore();
    if (_tabs.any((tab) => tab is _TermTab && tab.session.state == SessionState.connected)) {
      _background.askForNotifications().ignore();
    }
  }

  void _disconnectAll() {
    _forwards.stopAll().ignore();
    for (final tab in _tabs.whereType<_TermTab>()) {
      tab.session.disconnect();
    }
  }

  void _dispose(_Tab tab) {
    if (tab is _TermTab) tab.session.removeListener(_reportConnections);
    tab.dispose();
    WidgetsBinding.instance.addPostFrameCallback((_) => _reportConnections());
  }

  /// The hosts search, which a new connection (Ctrl+Shift+T) starts in.
  final _hostSearch = FocusNode(debugLabel: 'hostSearch');

  @override
  void dispose() {
    for (final tab in _tabs) {
      if (tab is _TermTab) tab.session.removeListener(_reportConnections);
      tab.dispose();
    }
    _background.onDisconnectAll = null;
    _forwards.removeListener(_reportConnections);
    _forwards.dispose();
    _hostSearch.dispose();
    _saveCommands.dispose();
    _commands.dispose();
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  /// To the hosts, typing into their search.
  void _newConnection() {
    setState(() {
      _selected = -1;
      _section = DeskSection.hosts;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _hostSearch.requestFocus());
  }

  /// The next or previous tab, the hosts counted as the first.
  void _cycle(int step) {
    final count = _tabs.length + 1;
    setState(() => _selected = (_selected + 1 + step) % count - 1);
  }

  void _closeOthers(int keep) {
    final kept = _tabs[keep];
    for (final tab in _tabs.where((tab) => tab != kept).toList()) {
      _dispose(tab);
    }
    setState(() {
      _tabs
        ..clear()
        ..add(kept);
      _selected = 0;
    });
  }

  /// The app's keys, as Windows Terminal has them: with Shift, so the
  /// shell's own Ctrl keys (Ctrl+W deletes a word) stay the shell's.
  Map<ShortcutActivator, VoidCallback> get _keys => {
    const SingleActivator(LogicalKeyboardKey.keyT, control: true, shift: true): _newConnection,
    const SingleActivator(LogicalKeyboardKey.keyW, control: true, shift: true): () {
      if (_selected >= 0) _close(_selected);
    },
    const SingleActivator(LogicalKeyboardKey.tab, control: true): () => _cycle(1),
    const SingleActivator(LogicalKeyboardKey.tab, control: true, shift: true): () => _cycle(-1),
    const SingleActivator(LogicalKeyboardKey.keyL, control: true, shift: true): widget.vault.lock,
    const SingleActivator(LogicalKeyboardKey.slash, control: true): () => showShortcuts(context),
    const SingleActivator(LogicalKeyboardKey.keyP, control: true, shift: true): _openPalette,
    const SingleActivator(LogicalKeyboardKey.keyS, control: true, shift: true): () {
      if (_selected < 0 || _term(_selected) == null) return;
      if (isDesktopLayout(context)) return setState(() => _side = _side == null ? SidePanelView.snippets : null);
      _runSnippet(_term(_selected)!);
    },
  };

  /// The saved hosts open in terminal tabs, in tab order, each once.
  List<String> get _openHostIds {
    final ids = <String>[];
    for (var i = 0; i < _tabs.length; i++) {
      final id = _term(i)?.target.hostId;
      if (id != null && !ids.contains(id)) ids.add(id);
    }
    return ids;
  }

  /// Saves the open hosts as a workspace, named by the user.
  Future<void> _saveWorkspace() async {
    final ids = _openHostIds;
    if (ids.isEmpty) return;
    final name = await showDialog<String>(context: context, builder: (_) => const _WorkspaceNameDialog());
    if (name == null || !mounted) return;
    await widget.vault.put(WorkspaceEntry(id: widget.vault.newId(), name: name, hostIds: ids));
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(AppLocalizations.of(context).workspaceSaved(name, ids.length))));
  }

  Future<void> _openWorkspace(WorkspaceEntry workspace) async {
    for (final id in workspace.hostIds) {
      final host = widget.vault.entry<HostEntry>(id);
      if (host == null || !mounted) continue;
      final target = await connectionTargetFor(context, widget.vault, host);
      if (target != null && mounted) _open(target);
    }
  }

  /// Everything there is to go to or do, found by typing: the open tabs,
  /// the saved hosts, the sections (on the desktop), and a few actions.
  void _openPalette() {
    final t = AppLocalizations.of(context);
    final desktop = isDesktopLayout(context);
    showCommandPalette(context, [
      for (final (i, tab) in _tabs.indexed)
        PaletteItem(
          icon: tab is _FilesTab ? Icons.folder_outlined : Icons.terminal_rounded,
          title: switch (tab) {
            _TermTab(:final session) => session.displayName,
            _FilesTab(:final title) => title,
          },
          kind: t.paletteOpenTab,
          run: () => setState(() => _selected = i),
        ),
      for (final host in widget.vault.hosts)
        PaletteItem(
          icon: Icons.dns_outlined,
          title: host.name,
          detail: host.label,
          kind: t.paletteConnect,
          run: () async {
            final target = await connectionTargetFor(context, widget.vault, host);
            if (target != null && mounted) _open(target);
          },
        ),
      if (desktop)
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
          PaletteItem(
            icon: icon,
            title: label,
            kind: t.paletteSection,
            run: () => setState(() {
              _section = section;
              _selected = -1;
            }),
          ),
      for (final w in widget.vault.workspaces)
        PaletteItem(
          icon: Icons.dashboard_outlined,
          title: w.name,
          kind: t.paletteWorkspace,
          run: () => _openWorkspace(w),
        ),
      PaletteItem(icon: Icons.lock_outline, title: t.lockNow, kind: t.paletteAction, run: widget.vault.lock),
      PaletteItem(
        icon: Icons.keyboard_outlined,
        title: t.keyboardShortcuts,
        kind: t.paletteAction,
        run: () => showShortcuts(context),
      ),
    ]);
  }

  /// Takes the app's keys before whatever has the focus (a terminal, a
  /// field), and without taking the focus itself: typing must reach the
  /// shell. Only while this page is on top: a page over it keeps its keys.
  bool _onKey(KeyEvent event) {
    if (event is! KeyDownEvent || !mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    for (final MapEntry(key: activator, value: action) in _keys.entries) {
      if (activator.accepts(event, HardwareKeyboard.instance)) {
        action();
        return true;
      }
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    _saveCommands;
    _forwards.addListener(_reportConnections);
    _background.onDisconnectAll = _disconnectAll;
    widget.connector.keepAlive = () {
      final seconds = widget.vault.preferences.keepAliveSeconds ?? PreferencesEntry.defaultKeepAliveSeconds;
      return seconds == 0 ? null : Duration(seconds: seconds);
    };
    // Every connection opened from here (sessions, files, forwarding) shows
    // a server's sign-in questions to the user.
    widget.connector.askLogin = ({required target, required name, required instruction, required prompts}) async =>
        mounted
        ? showLoginPromptDialog(context, target: target, name: name, instruction: instruction, prompts: prompts)
        : null;
    WidgetsBinding.instance.addPostFrameCallback((_) => _startForwards());
  }

  /// An authenticated connection to a saved host, for a forwarding rule.
  Future<SSHClient> _connectFor(BuildContext context, HostEntry host) async {
    final target = await connectionTargetFor(context, widget.vault, host, forShell: false);
    if (target == null) throw const ForwardException(ForwardProblem.connectFailed);
    return widget.connector.connect(target, promptHostKey: _promptHostKey);
  }

  /// A rule's connection to [host]: its sign-in is worked out once, so the
  /// rule connects again on its own, also while the vault is locked.
  RuleConnect _connectRule(BuildContext context, HostEntry host) {
    ConnectionTarget? target;
    return ({required attended}) async {
      final signIn = target ??= context.mounted
          ? await connectionTargetFor(context, widget.vault, host, forShell: false)
          : null;
      if (signIn == null) throw const ForwardCancelled();
      widget.connector.knownHosts.hold(host.id, signIn.addresses);
      return widget.connector.connect(
        signIn,
        promptHostKey: attended ? _promptHostKey : _declineHostKey,
        askUser: attended,
      );
    };
  }

  static Future<bool> _declineHostKey({
    required ConnectionTarget target,
    required KnownHost presented,
    required HostKeyStatus status,
    KnownHost? previous,
  }) async => false;

  /// The rules that start with the app, once the vault opens.
  Future<void> _startForwards() async {
    await widget.vault.whenUnlocked();
    for (final rule in widget.vault.forwards.where((rule) => rule.autoStart)) {
      final host = widget.vault.entry<HostEntry>(rule.hostId);
      if (!mounted) return;
      if (host != null && host.isSsh) await _forwards.start(rule, _connectRule(context, host), keepTrying: true);
    }
  }

  Future<bool> _keyOpens(BuildContext context, HostEntry host) async {
    final target = await connectionTargetFor(context, widget.vault, host, forShell: false);
    return target != null && await widget.connector.acceptsKey(target, promptHostKey: _promptHostKey);
  }

  Future<bool> _promptHostKey({
    required ConnectionTarget target,
    required KnownHost presented,
    required HostKeyStatus status,
    KnownHost? previous,
  }) async => mounted
      ? showHostKeyDialog(context, target: target, presented: presented, status: status, previous: previous)
      : false;

  void _openForwards() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PortForwardsPage(vault: widget.vault, manager: _forwards, connect: _connectRule),
      ),
    );
  }

  /// [attempt] counts automatic reconnections; one of those replaces its
  /// tab without switching to it.
  Future<void> _open(ConnectionTarget target, {int? replacing, int attempt = 0, String? runOnce}) async {
    final host = widget.vault.entry<HostEntry>(target.hostId);
    final session = TerminalSession(target, scrollback: TerminalOptions.of(widget.vault.preferences).scrollback)
      ..autocomplete = widget.vault.preferences.autocomplete ?? true
      ..reconnectAttempt = attempt
      ..runOnce = runOnce
      ..hostName = host?.name
      ..os = host?.os
      ..tint = host?.tint;
    if (host != null) session.onCommand = (command) => _commands.add(host.id, command);
    // A host whose system is not known yet learns it from this connection.
    if (host != null && host.os == null && host.isSsh) {
      session.onOsDetected = (os) {
        final latest = widget.vault.entry<HostEntry>(host.id);
        if (latest == null || latest.os != null) return;
        // Only the icon depends on it: a vault that cannot save now (locked
        // meanwhile) leaves it to the next connection.
        widget.vault.put(HostEntry.fromJson(latest.id, {...latest.dataJson(), 'os': os.name})).ignore();
      };
    }
    setState(() {
      if (replacing == null) {
        _tabs.add(_TermTab(session));
        _selected = _tabs.length - 1;
      } else {
        final old = _tabs[replacing];
        _dispose(old);
        _tabs[replacing] = _TermTab(session);
        // A reconnected terminal keeps its place in the split view.
        final place = _split.indexOf(old);
        if (place >= 0) _split[place] = _tabs[replacing];
        if (attempt == 0) _selected = replacing;
      }
    });
    session.addListener(_reportConnections);
    _reportConnections();
    // A local shell is not a server: it stays out of the synced history.
    if (target.protocol != ConnectionProtocol.local) recordHistory(widget.vault, session);
    if (widget.settings.value.sessionLogs) {
      try {
        session.log = await SessionLog.open(await sessionLogsDirectory(), target.label, DateTime.now());
      } catch (_) {
        // A log that cannot be written does not stop the session.
      }
      if (!mounted) return;
    }
    unawaited(session.start(widget.connector, _promptHostKey));
  }

  /// Connects the tab of [session] again, to [next] once it is known.
  Future<void> _reopen(TerminalSession session, Future<ConnectionTarget?> next) async {
    final target = await next;
    final i = _tabs.indexWhere((tab) => tab is _TermTab && tab.session == session);
    if (target != null && mounted && i >= 0) await _open(target, replacing: i);
  }

  /// Shows every terminal in a grid, or one again.
  /// Shows the split view, or one terminal again. Turned on with nothing
  /// chosen, it takes the selected terminal and the newest other one.
  void _toggleSplit() {
    setState(() {
      if (_splitShown) {
        _grid = false;
        return;
      }
      _split.removeWhere((tab) => !_tabs.contains(tab));
      final current = _tabs[_selected];
      if (!_split.contains(current) && _split.length < _maxPanes) _split.add(current);
      if (_gridTabs.length < 2) {
        for (var i = _tabs.length - 1; i >= 0; i--) {
          if (_term(i) != null && !_split.contains(_tabs[i])) {
            _split.add(_tabs[i]);
            break;
          }
        }
      }
      _grid = true;
    });
  }

  /// Puts [dragged] into the split view beside [target], before or after it
  /// (in reading order, so the side it was dropped on). [target] joins too
  /// when it was shown alone; the dragged terminal becomes the active one.
  void _placeInSplit(_Tab dragged, _Tab target, {required bool after}) {
    if (dragged == target) return;
    setState(() {
      _split.removeWhere((tab) => !_tabs.contains(tab));
      if (!_split.contains(target)) _split.add(target);
      final moving = _split.remove(dragged);
      if (!moving && _split.length >= _maxPanes) return;
      _split.insert(_split.indexOf(target) + (after ? 1 : 0), dragged);
      _grid = true;
      _selected = _tabs.indexOf(dragged);
    });
  }

  /// Takes a terminal out of the split view; it stays open as a tab.
  void _removeFromSplit(_Tab tab) {
    setState(() {
      _split.remove(tab);
      if (_gridTabs.length < 2) {
        _grid = false;
      } else if (_tabs.indexOf(tab) == _selected) {
        // The split view stays on screen, with another of its terminals active.
        _selected = _gridTabs.first;
      }
    });
  }

  /// While a terminal is dragged over [target], its two halves take it:
  /// before or after [target], as the side shows. They let every click
  /// through to the terminal beneath.
  Widget _dropHalves(_Tab target) {
    final c = context.colors;
    Widget half({required bool after}) => Expanded(
      child: DragTarget<_Tab>(
        onWillAcceptWithDetails: (d) => d.data != target && d.data is _TermTab,
        onAcceptWithDetails: (d) => _placeInSplit(d.data, target, after: after),
        // The box itself takes no clicks: they reach the terminal.
        builder: (context, offered, _) => IgnorePointer(
          child: ColoredBox(
            key: ValueKey('drop-${after ? 'after' : 'before'}-${_tabs.indexOf(target)}'),
            color: offered.isEmpty ? Colors.transparent : c.brand.withValues(alpha: 0.22),
          ),
        ),
      ),
    );
    return Positioned.fill(
      // Stretched: an empty box is otherwise as high as nothing.
      child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [half(after: false), half(after: true)]),
    );
  }

  /// One pane of the grid. A click on another pane makes it the active one,
  /// whose tab is selected and whose actions the bar shows. Its handle is
  /// dragged to another place in the split view, as a tab is from the bar;
  /// its other button takes it out of the split view.
  Widget _pane(int i) {
    final c = context.colors;
    final t = AppLocalizations.of(context);
    final active = i == _selected;
    final tab = _tabs[i];
    Widget button(Widget icon) => Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(color: c.surface.withValues(alpha: 0.85), borderRadius: BorderRadius.circular(6)),
      child: icon,
    );
    return Listener(
      onPointerDown: active ? null : (_) => setState(() => _selected = i),
      child: Container(
        key: ValueKey('pane-$i'),
        foregroundDecoration: BoxDecoration(
          border: Border.all(color: active ? c.brand : c.line, width: active ? 2 : 1),
        ),
        child: Stack(
          children: [
            Positioned.fill(child: _panel(i)),
            _dropHalves(tab),
            PositionedDirectional(
              top: 4,
              end: 4,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Draggable<_Tab>(
                    key: ValueKey('paneHandle-$i'),
                    data: tab,
                    feedback: _dragChip(context, tab),
                    child: Tooltip(
                      message: t.movePane,
                      child: MouseRegion(
                        cursor: SystemMouseCursors.grab,
                        child: button(Icon(Icons.drag_indicator_rounded, size: 16, color: c.muted)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Tooltip(
                    message: t.removeFromSplit,
                    child: InkWell(
                      key: ValueKey('paneRemove-$i'),
                      borderRadius: BorderRadius.circular(6),
                      onTap: () => _removeFromSplit(tab),
                      child: button(Icon(Icons.close_fullscreen_rounded, size: 16, color: c.muted)),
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

  Widget _panel(int i) {
    final tab = _tabs[i];
    if (tab is _FilesTab) {
      return FilesPage(
        key: ObjectKey(tab),
        browser: tab.browser,
        title: tab.title,
        otherServer: (context) => pickOtherServer(context, widget.vault, _connectFor, except: tab.title),
      );
    }
    final session = (tab as _TermTab).session;
    return ListenableBuilder(
      key: ObjectKey(session),
      listenable: widget.vault,
      builder: (context, _) {
        final prefs = widget.vault.preferences;
        final panel = TerminalPanel(
          session: session,
          showKeyBar: widget.showKeyBar,
          onReconnect: () => _open(session.target, replacing: i),
          onAutoReconnect: (attempt) => _open(session.target, replacing: i, attempt: attempt),
          onSignInAgain: () => _reopen(session, signInAgain(context, widget.vault, session)),
          onEditHost: failedHostOf(widget.vault, session) == null
              ? null
              : () => _reopen(session, editFailedHost(context, widget.vault, session)),
          theme: themeById(prefs.terminalTheme).theme,
          fontSize: prefs.fontSize ?? defaultFontSize,
          onFontSize: (size) => widget.vault.put(prefs.copyWith(fontSize: size)),
          snippets: {for (final x in widget.vault.snippets) x.name: x.command},
          options: TerminalOptions.of(prefs),
        );
        if (!_dropSupported) return panel;
        final t = AppLocalizations.of(context);
        final c = context.colors;
        return DropTarget(
          onDragEntered: (_) => setState(() => _dragOver = i),
          onDragExited: (_) => setState(() => _dragOver = null),
          onDragDone: (detail) {
            setState(() => _dragOver = null);
            _dropped(session, [for (final f in detail.files) f.path]);
          },
          child: Stack(
            children: [
              panel,
              if (_dragOver == i)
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
      },
    );
  }

  /// Files can be dragged in from the desktop's file manager.
  static final _dropSupported = Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  /// Runs a snippet once in a new session on each of [hosts]; on the desktop
  /// they show side by side.
  Future<void> _runOnHosts(SnippetEntry snippet, List<HostEntry> hosts) async {
    // Asked once, the same values on every host.
    final command = await snippetCommandToRun(context, snippet);
    if (command == null || !mounted) return;
    final before = _tabs.length;
    for (final host in hosts) {
      final target = await connectionTargetFor(context, widget.vault, host, forShell: false);
      if (!mounted) return;
      if (target != null) unawaited(_open(target, runOnce: command));
    }
    final opened = _tabs.skip(before).take(_maxPanes).toList();
    if (opened.isEmpty) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
    if (opened.length < 2 || !isDesktopLayout(context)) return;
    setState(() {
      _split
        ..clear()
        ..addAll(opened);
      _grid = true;
      _selected = _tabs.indexOf(opened.first);
    });
  }

  /// Runs a snippet here, or opens a session on each chosen host and runs
  /// it there.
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
        final t = AppLocalizations.of(context);
        final command = await snippetCommandToRun(context, snippet, action: t.paste);
        if (command != null) session.paste(command.trimRight());
      case RunOnHosts(:final snippet, :final hosts):
        return _runOnHosts(snippet, hosts);
    }
    session.focusTerminal?.call();
  }

  void _openFiles(TerminalSession session) {
    final target = session.target;
    _showFiles(FileBrowser(session.openSftp), '${target.username}@${target.host}');
  }

  /// The terminal a drag is over, to show where the files will go.
  int? _dragOver;

  /// Files dropped on a terminal: over SSH they are uploaded to the
  /// server's home folder, shown in a files tab with their progress; in a
  /// local terminal their paths are typed, quoted, as a terminal does.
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
    final target = session.target;
    final browser = FileBrowser(session.openSftp);
    await browser.start();
    if (!mounted) {
      browser.dispose();
      return;
    }
    _showFiles(browser, '${target.username}@${target.host}');
    await uploadDropped(browser, paths);
  }

  /// Files open as a tab beside the terminals on the desktop, and as a page
  /// on a phone.
  void _showFiles(FileBrowser browser, String title) {
    if (isDesktopLayout(context)) {
      setState(() {
        _tabs.add(_FilesTab(browser, title));
        _selected = _tabs.length - 1;
      });
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => FilesPage(
          browser: browser,
          title: title,
          otherServer: (context) => pickOtherServer(context, widget.vault, _connectFor, except: title),
        ),
      ),
    );
  }

  void _close(int index) {
    setState(() {
      _split.remove(_tabs[index]);
      if (_gridTabs.length < 2) _grid = false;
      _dispose(_tabs.removeAt(index));
      // Keep showing the same session when a tab before it closes; when the
      // shown tab closes, show its left neighbour (or the new connection tab).
      if (index <= _selected) _selected--;
    });
  }

  /// The tabs, and the selected session's actions beside them.
  Widget _sessionBar(BuildContext context, {required bool showHome}) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return Row(
      children: [
        Expanded(
          child: _TabStrip(
            inSplit: _split.toSet(),
            tabs: _tabs,
            selected: _selected,
            showHome: showHome,
            onSelect: (i) => setState(() => _selected = i),
            onClose: _close,
            onCloseOthers: _closeOthers,
            onSaveWorkspace: _openHostIds.isEmpty ? null : _saveWorkspace,
          ),
        ),
        if (_selected >= 0 && _term(_selected) != null)
          ListenableBuilder(
            listenable: _term(_selected)!,
            builder: (context, _) {
              final session = _term(_selected)!;
              final connected = session.state == SessionState.connected;
              final terminals = [for (var i = 0; i < _tabs.length; i++) _term(i)].nonNulls.length;
              final canSplit = terminals > 1 && MediaQuery.sizeOf(context).width >= _splitMinWidth;
              if (!connected && terminals < 2) return const SizedBox.shrink();
              // Compact, as tools in a tab bar are.
              final barButton = OutlinedButton.styleFrom(
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                visualDensity: VisualDensity.compact,
              );
              // The same band as the tabs beside it.
              return Container(
                height: 44,
                padding: const EdgeInsetsDirectional.only(end: 8),
                decoration: BoxDecoration(
                  color: Color.alphaBlend(c.ink.withValues(alpha: 0.035), c.page),
                  border: Border(bottom: BorderSide(color: c.line)),
                ),
                child: Row(
                  children: [
                    if (canSplit) ...[
                      IconButton(
                        key: const ValueKey('splitView'),
                        tooltip: _splitShown ? t.unsplitView : t.splitView,
                        isSelected: _splitShown,
                        icon: const Icon(Icons.vertical_split_outlined),
                        selectedIcon: const Icon(Icons.vertical_split),
                        onPressed: _toggleSplit,
                      ),
                      const SizedBox(width: 4),
                    ],
                    if (terminals > 1) ...[
                      IconButton(
                        key: const ValueKey('broadcast'),
                        tooltip: t.broadcastInput,
                        isSelected: _broadcast,
                        icon: const Icon(Icons.cell_tower_outlined),
                        selectedIcon: Icon(Icons.cell_tower, color: c.danger),
                        onPressed: () => setState(() => _broadcast = !_broadcast),
                      ),
                      if (_broadcast) ...[
                        Text(
                          t.broadcastOn(terminals),
                          style: TextStyle(color: c.danger, fontWeight: FontWeight.w700, fontSize: 13),
                        ),
                        const SizedBox(width: 12),
                      ] else
                        const SizedBox(width: 4),
                    ],
                    if (connected) ...[
                      OutlinedButton.icon(
                        style: barButton,
                        key: const ValueKey('openSnippetPicker'),
                        onPressed: () =>
                            isDesktopLayout(context) ? _showSide(SidePanelView.snippets) : _runSnippet(session),
                        icon: const Icon(Icons.code_rounded, size: 18),
                        label: Text(t.snippetsTitle),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        style: barButton,
                        key: const ValueKey('openCommands'),
                        onPressed: () => isDesktopLayout(context)
                            ? _showSide(SidePanelView.commands)
                            : showCommandHistory(context, widget.vault, session, store: _commands),
                        icon: const Icon(Icons.history_rounded, size: 18),
                        label: Text(t.commandsTitle),
                      ),
                      if (session.isSsh) ...[
                        const SizedBox(width: 8),
                        OutlinedButton.icon(
                          style: barButton,
                          key: const ValueKey('openFiles'),
                          onPressed: () => _openFiles(session),
                          icon: const Icon(Icons.folder_open_rounded, size: 18),
                          label: Text(t.filesTitle),
                        ),
                      ],
                    ],
                  ],
                ),
              );
            },
          ),
      ],
    );
  }

  /// The selected session, the grid, or [home] when no session is chosen.
  Widget _content(BuildContext context, Widget home) {
    final wide = MediaQuery.sizeOf(context).width >= _splitMinWidth;
    if (!_splitShown || !wide) {
      final single = IndexedStack(
        index: _selected + 1,
        children: [home, for (final (i, _) in _tabs.indexed) _panel(i)],
      );
      // A terminal shown alone takes another dropped on it: the two split.
      if (!wide || _selected < 0 || _term(_selected) == null) return single;
      return Stack(
        children: [
          Positioned.fill(child: single),
          _dropHalves(_tabs[_selected]),
        ],
      );
    }
    // As square as it gets: two side by side, four in two rows, and so on;
    // a shorter last row's panes are wider.
    final panes = _gridTabs;
    final columns = sqrt(panes.length).ceil();
    return ResizableGrid(
      rows: [
        for (var row = 0; row < panes.length; row += columns) [for (final i in panes.skip(row).take(columns)) _pane(i)],
      ],
    );
  }

  /// A sidebar with the sections, the tabs above the content: a desktop
  /// app, not a phone screen stretched.
  Widget _desktop(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      body: Row(
        children: [
          DesktopSidebar(
            section: _section,
            sectionShown: _selected < 0,
            onSection: (s) => setState(() {
              _section = s;
              _selected = -1;
            }),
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
                  if (_tabs.isNotEmpty) _sessionBar(context, showHome: false),
                  Expanded(
                    // Each section keeps its own state while another shows.
                    child: Row(
                      children: [
                        Expanded(
                          child: _content(
                            context,
                            KeyedSubtree(key: ValueKey(_section), child: deskSectionTheme(context, _sectionPage())),
                          ),
                        ),
                        if (_side case final view? when _selected >= 0 && _term(_selected) != null)
                          TerminalSidePanel(
                            vault: widget.vault,
                            store: _commands,
                            session: _term(_selected)!,
                            view: view,
                            onView: (v) => setState(() => _side = v),
                            onSnippet: (choice) => _useSnippet(_term(_selected)!, choice),
                            onClose: () => setState(() => _side = null),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Every change to the tabs rebuilds, so the wiring follows them.
    _wireBroadcast();
    if (isDesktopLayout(context)) return _desktop(context);
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final dark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      appBar: AppBar(
        backgroundColor: c.desk,
        foregroundColor: c.deskInk,
        titleSpacing: 16,
        title: Row(
          children: [
            TildeckLogo(tile: c.deskBright, stroke: c.desk, size: 26),
            const SizedBox(width: 10),
            Text(t.appName, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 20)),
          ],
        ),
        actions: [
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
          // The rest in one menu, so the bar fits a phone.
          PopupMenuButton<String>(
            key: const ValueKey('moreMenu'),
            tooltip: t.moreActions,
            iconColor: c.deskMuted,
            onSelected: (action) {
              switch (action) {
                case 'settings':
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => SettingsPage(
                        vault: widget.vault,
                        settings: widget.settings,
                        sync: widget.sync,
                        biometrics: widget.biometrics,
                      ),
                    ),
                  );
                case 'language':
                  widget.onToggleLocale();
                case 'theme':
                  widget.onToggleTheme();
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                key: const ValueKey('openSettings'),
                value: 'settings',
                child: ListTile(leading: const Icon(Icons.settings_outlined), title: Text(t.settingsTitle)),
              ),
              PopupMenuItem(
                value: 'language',
                child: ListTile(leading: const Icon(Icons.translate_rounded), title: Text(_otherLanguageName(context))),
              ),
              PopupMenuItem(
                value: 'theme',
                child: ListTile(
                  leading: Icon(dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined),
                  title: Text(dark ? t.switchToLight : t.switchToDark),
                ),
              ),
            ],
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            _sessionBar(context, showHome: true),
            Expanded(child: _content(context, _hostsPage(desktop: false))),
          ],
        ),
      ),
    );
  }

  /// The other language, named in its own language.
  String _otherLanguageName(BuildContext context) {
    final other = Localizations.localeOf(context).languageCode == 'he' ? const Locale('en') : const Locale('he');
    return lookupAppLocalizations(other).nativeLanguageName;
  }
}

/// Asks for a tab name; an empty one brings back the connection label.
Future<void> _rename(BuildContext context, TerminalSession session) async {
  final name = await showDialog<String>(
    context: context,
    builder: (_) => _RenameDialog(initial: session.title ?? ''),
  );
  if (name != null) session.rename(name);
}

class _RenameDialog extends StatefulWidget {
  const _RenameDialog({required this.initial});

  final String initial;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final _name = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(t.renameTab),
      content: TextField(
        key: const ValueKey('tabName'),
        controller: _name,
        autofocus: true,
        onSubmitted: (_) => Navigator.pop(context, _name.text),
        decoration: InputDecoration(labelText: t.tabNameLabel, helperText: t.tabNameHelp),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(onPressed: () => Navigator.pop(context, _name.text), child: Text(t.save)),
      ],
    );
  }
}

class _TabStrip extends StatelessWidget {
  const _TabStrip({
    required this.inSplit,
    required this.tabs,
    required this.selected,
    required this.onSelect,
    required this.onClose,
    required this.onCloseOthers,
    required this.showHome,
    this.onSaveWorkspace,
  });

  final ValueChanged<int> onCloseOthers;

  /// Saves the open hosts as a workspace; null when none are saved hosts.
  final VoidCallback? onSaveWorkspace;

  final List<_Tab> tabs;
  final int selected;

  /// The tabs in the split view, marked as such.
  final Set<_Tab> inSplit;

  /// The hosts tab; on the desktop the sidebar takes its place.
  final bool showHome;
  final ValueChanged<int> onSelect;
  final ValueChanged<int> onClose;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;

    Widget tab({
      required bool on,
      required Widget Function(bool hover) child,
      required VoidCallback onTap,
      VoidCallback? onRename,
      VoidCallback? onMiddleClick,
      void Function(Offset at)? onMenu,
      Key? key,
    }) => _BrowserTab(
      key: key,
      on: on,
      onTap: onTap,
      onRename: onRename,
      onMiddleClick: onMiddleClick,
      onMenu: onMenu,
      child: child,
    );

    /// The close button: on the shown tab, and on another under the pointer.
    Widget closeButton(int i, bool hover) {
      final visible = i == selected || hover;
      return IgnorePointer(
        ignoring: !visible,
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 120),
          opacity: visible ? 1 : 0,
          child: IconButton(
            tooltip: t.closeSession,
            visualDensity: VisualDensity.compact,
            iconSize: 15,
            color: c.muted,
            icon: const Icon(Icons.close_rounded),
            onPressed: () => onClose(i),
          ),
        ),
      );
    }

    Future<void> menu(Offset at, int i, TerminalSession? session) async {
      final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
      final action = await showMenu<String>(
        context: context,
        position: RelativeRect.fromRect(at & const Size(1, 1), Offset.zero & overlay.size),
        items: [
          if (session != null)
            PopupMenuItem(key: const ValueKey('tabRename'), value: 'rename', child: Text(t.renameTab)),
          PopupMenuItem(key: const ValueKey('tabClose'), value: 'close', child: Text(t.closeSession)),
          if (tabs.length > 1)
            PopupMenuItem(key: const ValueKey('tabCloseOthers'), value: 'others', child: Text(t.closeOtherTabs)),
          if (onSaveWorkspace != null)
            PopupMenuItem(key: const ValueKey('tabSaveWorkspace'), value: 'workspace', child: Text(t.saveWorkspace)),
        ],
      );
      if (!context.mounted) return;
      switch (action) {
        case 'rename':
          await _rename(context, session!);
        case 'close':
          onClose(i);
        case 'others':
          onCloseOthers(i);
        case 'workspace':
          onSaveWorkspace?.call();
      }
    }

    // Browser tabs: they stand on the line under them, and the shown one
    // opens onto the content below.
    return Container(
      height: 44,
      decoration: BoxDecoration(
        color: Color.alphaBlend(c.ink.withValues(alpha: 0.035), c.page),
        border: Border(bottom: BorderSide(color: c.line)),
      ),
      padding: const EdgeInsetsDirectional.only(start: 8, end: 8, top: 6),
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          for (final (i, item) in tabs.indexed)
            ListenableBuilder(
              listenable: item.changes,
              builder: (context, _) {
                final session = switch (item) {
                  _TermTab(:final session) => session,
                  _FilesTab() => null,
                };
                final shown = tab(
                  key: ValueKey('tab-$i'),
                  on: i == selected,
                  onTap: () => onSelect(i),
                  onRename: session == null ? null : () => _rename(context, session),
                  onMiddleClick: () => onClose(i),
                  onMenu: (at) => menu(at, i, session),
                  child: (hover) => Row(
                    mainAxisSize: MainAxisSize.min,
                    children: switch (item) {
                      _TermTab(:final session) => [
                        if (inSplit.contains(item)) ...[
                          Icon(Icons.grid_view_rounded, size: 13, color: c.brand),
                          const SizedBox(width: 6),
                        ],
                        _SessionMark(
                          session: session,
                          ring: i == selected ? c.page : Color.alphaBlend(c.ink.withValues(alpha: 0.035), c.page),
                        ),
                        const SizedBox(width: 8),
                        // A connection label is Latin content: always LTR. A
                        // name the user gave keeps its own direction.
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 180),
                          child: Text(
                            session.displayName,
                            textDirection: session.namedByAddress ? TextDirection.ltr : null,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: i == selected ? c.ink : c.muted,
                              fontWeight: i == selected ? FontWeight.w600 : FontWeight.w500,
                            ),
                          ),
                        ),
                        const SizedBox(width: 2),
                        closeButton(i, hover),
                      ],
                      _FilesTab(:final title) => [
                        Icon(Icons.folder_open_rounded, size: 16, color: c.brand),
                        const SizedBox(width: 8),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 180),
                          child: Text(
                            title,
                            textDirection: TextDirection.ltr,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: i == selected ? c.ink : c.muted,
                              fontWeight: i == selected ? FontWeight.w600 : FontWeight.w500,
                            ),
                          ),
                        ),
                        const SizedBox(width: 2),
                        closeButton(i, hover),
                      ],
                    },
                  ),
                );
                // A terminal's tab is dragged onto a terminal to split
                // beside it, on the side it is dropped.
                if (item is! _TermTab) return shown;
                return Draggable<_Tab>(
                  key: ValueKey('tabDrag-$i'),
                  data: item,
                  // Pulled down out of the bar; sideways the bar scrolls.
                  affinity: Axis.vertical,
                  feedback: _dragChip(context, item),
                  child: shown,
                );
              },
            ),
          if (showHome)
            tab(
              key: const ValueKey('hostsTab'),
              on: selected == -1,
              onTap: () => onSelect(-1),
              child: (_) => Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.dns_outlined, size: 18, color: c.brand),
                  const SizedBox(width: 6),
                  Text(
                    t.hostsTitle,
                    style: TextStyle(color: c.brand, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(width: 6),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Asks for a new workspace's name.
class _WorkspaceNameDialog extends StatefulWidget {
  const _WorkspaceNameDialog();

  @override
  State<_WorkspaceNameDialog> createState() => _WorkspaceNameDialogState();
}

class _WorkspaceNameDialogState extends State<_WorkspaceNameDialog> {
  final _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    if (name.isNotEmpty) Navigator.pop(context, name);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(t.saveWorkspace),
      content: TextField(
        key: const ValueKey('workspaceName'),
        controller: _name,
        autofocus: true,
        decoration: InputDecoration(labelText: t.workspaceNameLabel, hintText: t.workspaceNameHint),
        onSubmitted: (_) => _save(),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(key: const ValueKey('saveWorkspaceConfirm'), onPressed: _save, child: Text(t.save)),
      ],
    );
  }
}

/// What follows the pointer while a terminal is dragged: its name.
Widget _dragChip(BuildContext context, _Tab tab) {
  final c = context.colors;
  final title = switch (tab) {
    _TermTab(:final session) => session.displayName,
    _FilesTab(:final title) => title,
  };
  return Material(
    color: c.brand,
    borderRadius: BorderRadius.circular(8),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Text(
        title,
        style: TextStyle(color: c.brandContrast, fontWeight: FontWeight.w700),
      ),
    ),
  );
}

/// One tab of the bar, as a browser draws it: the shown one in the content's
/// colour, joined to it; the others plain, lit under the pointer.
class _BrowserTab extends StatefulWidget {
  const _BrowserTab({
    super.key,
    required this.on,
    required this.onTap,
    required this.child,
    this.onRename,
    this.onMiddleClick,
    this.onMenu,
  });

  final bool on;
  final VoidCallback onTap;
  final VoidCallback? onRename;
  final VoidCallback? onMiddleClick;
  final void Function(Offset at)? onMenu;
  final Widget Function(bool hover) child;

  @override
  State<_BrowserTab> createState() => _BrowserTabState();
}

class _BrowserTabState extends State<_BrowserTab> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const radius = BorderRadius.vertical(top: Radius.circular(9));
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 2),
      // A middle click closes a tab, as in a browser.
      child: Listener(
        onPointerDown: (e) {
          if (e.buttons == kMiddleMouseButton) widget.onMiddleClick?.call();
        },
        child: MouseRegion(
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: widget.on
                  ? c.page
                  : _hover
                  ? c.raised.withValues(alpha: 0.7)
                  : Colors.transparent,
              borderRadius: radius,
            ),
            foregroundDecoration: BoxDecoration(
              // The shown tab's top edge in the brand's colour.
              border: widget.on ? Border(top: BorderSide(color: c.brand, width: 2)) : null,
            ),
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                borderRadius: radius,
                onTap: widget.onTap,
                onDoubleTap: widget.onRename,
                onLongPress: widget.onRename,
                onSecondaryTapUp: widget.onMenu == null ? null : (d) => widget.onMenu!(d.globalPosition),
                child: Semantics(
                  selected: widget.on,
                  // Marks the shown tab, for tests and screen readers alike.
                  child: KeyedSubtree(
                    key: widget.on ? const ValueKey('shownTab') : null,
                    child: Padding(
                      padding: const EdgeInsetsDirectional.fromSTEB(12, 4, 4, 4),
                      child: widget.child(_hover),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A tab's mark: the host's, with the connection's state as a dot on its
/// corner; the dot alone for a terminal that is not a saved host.
class _SessionMark extends StatelessWidget {
  const _SessionMark({required this.session, required this.ring});

  final TerminalSession session;

  /// The tab's colour, around the dot.
  final Color ring;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final state = switch (session.state) {
      SessionState.connected => c.success,
      SessionState.connecting => c.brandBright,
      SessionState.closed => session.problem == null ? c.muted : c.danger,
    };
    if (session.hostName == null) {
      return Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(shape: BoxShape.circle, color: state),
      );
    }
    return SizedBox.square(
      dimension: 20,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          HostAvatar(
            os: session.os,
            tint: session.tint,
            serial: session.target.protocol == ConnectionProtocol.serial,
            telnet: session.target.protocol == ConnectionProtocol.telnet,
            size: 20,
          ),
          PositionedDirectional(
            end: -3,
            bottom: -3,
            child: Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: state,
                border: Border.all(color: ring, width: 2),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
