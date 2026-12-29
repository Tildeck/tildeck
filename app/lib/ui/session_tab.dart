import 'dart:async';

import 'package:flutter/material.dart';

import '../database/server_databases.dart';
import '../l10n/app_localizations.dart';
import '../ssh/file_browser.dart';
import '../ssh/ssh_connector.dart';
import '../ssh/terminal_session.dart';
import '../terminal/pane_tree.dart';
import '../theme.dart';
import 'file_texts.dart' show ltr;
import 'databases_page.dart' show DatabasesPageState;
import 'files_page.dart' show FilesPageState;
import 'host_avatar.dart';

sealed class StripTab {
  Listenable get changes;
  String get title;
  bool get titleIsAddress;
  String? get program => null;
  String? get folder => null;
  SessionState get state;
  bool get failed;
  int? get reconnectIn => null;
  bool get unread => false;
  bool get waitsForUser => false;
}

final class WorkspaceTab extends StripTab {
  WorkspaceTab(this.root, {required this.active});

  PaneNode<TerminalTab> root;
  TerminalTab active;
  bool focusMode = false;
  String? name;
  String? savedId;
  String? savedAs;

  List<TerminalTab> get panes => root.panes;

  @override
  Listenable get changes => Listenable.merge([for (final tab in panes) tab.changes]);

  @override
  String get title => name ?? panes.map((tab) => tab.title).join(', ');

  @override
  bool get titleIsAddress => name == null && panes.every((tab) => tab.titleIsAddress);

  @override
  SessionState get state {
    final states = {for (final tab in panes) tab.state};
    return [SessionState.connected, SessionState.connecting, SessionState.closed].firstWhere(states.contains);
  }

  @override
  bool get failed => panes.any((tab) => tab.failed);

  @override
  bool get unread => panes.any((tab) => tab.unread);

  @override
  bool get waitsForUser => panes.any((tab) => tab.waitsForUser);
}

sealed class SessionTab extends StripTab {
  final panelKey = GlobalKey();

  bool get closingInterrupts => false;
  Set<Object> get connections;
  bool get open => state != SessionState.closed || reconnectIn != null;

  void dispose();
}

final class TerminalTab extends SessionTab {
  TerminalTab(this.session) {
    session.addListener(_followCommand);
  }

  final TerminalSession session;
  bool withoutMosh = false;
  final focus = FocusNode(debugLabel: 'terminal');
  final area = FocusNode(debugLabel: 'terminalArea', canRequestFocus: false, skipTraversal: true);

  @override
  late final Listenable changes = Listenable.merge([session, session.programTitle, _command]);

  final _command = ValueNotifier<String?>(null);
  Timer? _shownSoon;
  String? _latest;
  static const _longerThanAMoment = Duration(milliseconds: 400);

  void _followCommand() {
    final running = session.runningCommand;
    if (running == _latest) return;
    _latest = running;
    _command.value = null;
    _shownSoon?.cancel();
    if (running != null) _shownSoon = Timer(_longerThanAMoment, () => _command.value = running);
  }

  @override
  String get title => session.displayName;

  static const _longestProgram = 80;

  @override
  String? get program {
    final title = session.programTitle.value, command = _command.value;
    final shown = session.titledWhileRunning ? title ?? command : command ?? title;
    final set = shown ?? _lastPartOf(folder);
    if (set == null || set == this.title || session.showsPassword(set)) return null;
    return set.length <= _longestProgram ? set : '${String.fromCharCodes(set.runes.take(_longestProgram))}\u2026';
  }

  static String? _lastPartOf(String? folder) =>
      folder?.split('/').where((part) => part.isNotEmpty).lastOrNull ?? folder;

  @override
  String? get folder => session.reportedFolder;

  @override
  bool get titleIsAddress => session.namedByAddress;

  @override
  SessionState get state => session.state;

  @override
  bool get failed => session.problem != null;

  @override
  int? get reconnectIn => session.reconnectIn;

  @override
  bool get unread => session.unread;

  @override
  bool get waitsForUser => session.waitsForUser;

  @override
  bool get closingInterrupts => state == SessionState.connected;

  @override
  Set<Object> get connections => {?session.client};

  @override
  void dispose() {
    _shownSoon?.cancel();
    session.dispose();
    _command.dispose();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      focus.dispose();
      area.dispose();
    });
  }
}

final class FilesTab extends SessionTab {
  FilesTab(
    this.browser, {
    required this._address,
    required Future<ConnectionTarget?> Function() terminalTarget,
    this.hostName,
    this.origin,
  }) : _ownTerminalTarget = terminalTarget {
    _follow();
  }

  final FileBrowser browser;
  final String _address;
  final String? hostName;
  final ({TerminalSession session, ConnectionTarget target})? origin;
  final Future<ConnectionTarget?> Function() _ownTerminalTarget;
  final page = GlobalKey<FilesPageState>();
  VoidCallback? onClosed;

  final _changes = _Changes();
  var _followed = <FileBrowser>{};

  Set<FileBrowser> get _servers => {browser, ...browser.shownServers};

  void _follow() {
    final now = _servers;
    for (final gone in _followed.difference(now)) {
      gone.removeListener(_changed);
    }
    for (final added in now.difference(_followed)) {
      added.addListener(_changed);
    }
    _followed = now;
  }

  void _changed() {
    _follow();
    _changes.notify();
  }

  String get address => browser.serverTitle ?? _address;

  bool get _showsOwn => browser.shownServers.contains(browser);

  bool isOver(TerminalSession session) =>
      _showsOwn && origin?.session == session && session.target.reachesSameServer(origin!.target);

  Future<ConnectionTarget?> terminalTarget() =>
      _showsOwn ? _ownTerminalTarget() : browser.shownServers.first.terminalTarget?.call() ?? Future.value();

  void disconnect() => browser.disconnect();

  void reconnect() {
    final shown = browser.shownServers;
    final lost = shown.where((server) => !server.store.connected);
    for (final server in lost.isEmpty ? shown : lost) {
      server.reconnect();
    }
  }

  @override
  Listenable get changes => _changes;

  List<String> get _names => browser.shownNames(hostName ?? address);

  @override
  String get title => _names.join(' · ');

  @override
  bool get titleIsAddress => hostName == null || !_names.contains(hostName);

  @override
  SessionState get state {
    final shown = browser.shownServers;
    if (shown.any((server) => server.store.connected)) return SessionState.connected;
    return shown.any((server) => server.loading || (!server.dropped && server.problem == null))
        ? SessionState.connecting
        : SessionState.closed;
  }

  @override
  int? get reconnectIn => state != SessionState.closed
      ? null
      : browser.shownServers.map((server) => server.store.reconnection.waiting).nonNulls.firstOrNull;

  @override
  bool get failed => state == SessionState.closed;

  @override
  Set<Object> get connections => {for (final server in _servers) server.store.connection};

  @override
  void dispose() {
    onClosed?.call();
    for (final server in _followed) {
      server.removeListener(_changed);
    }
    browser.dispose();
  }
}

final class DatabasesTab extends SessionTab {
  DatabasesTab(this.databases, {required this.origin, required this.serverName, required this.serverIsAddress});

  final ServerDatabases databases;
  final TerminalSession origin;
  final String serverName;
  final bool serverIsAddress;
  final page = GlobalKey<DatabasesPageState>();

  OpenDatabase? get _shown => databases.open;

  @override
  Listenable get changes => databases;

  @override
  String get title => switch (_shown) {
    final shown? => '${shown.name} · $serverName',
    null => serverName,
  };

  @override
  bool get titleIsAddress => serverIsAddress;

  @override
  SessionState get state {
    final shown = _shown;
    final isBusy = shown == null ? databases.isBusy : shown.browser.loading || shown.editor.running;
    final isConnected = shown == null ? databases.link.current != null : shown.isConnected;
    return isConnected
        ? SessionState.connected
        : isBusy
        ? SessionState.connecting
        : SessionState.closed;
  }

  @override
  bool get failed => state == SessionState.closed;

  @override
  bool get closingInterrupts => _shown?.closingInterrupts ?? false;

  @override
  Set<Object> get connections => {?databases.link.current};

  @override
  void dispose() => databases.dispose();
}

final class LogTab extends SessionTab {
  LogTab(this.title, this.page);

  @override
  final String title;
  final Widget Function(VoidCallback leave) page;
  final navigator = GlobalKey<NavigatorState>();
  final _closed = Completer<void>();
  Future<void> get closed => _closed.future;

  @override
  final Listenable changes = const _Unchanging();

  @override
  bool get titleIsAddress => false;

  @override
  SessionState get state => SessionState.closed;

  @override
  bool get failed => false;

  @override
  Set<Object> get connections => const {};

  @override
  void dispose() => _closed.complete();
}

class _Unchanging extends Listenable {
  const _Unchanging();

  @override
  void addListener(VoidCallback listener) {}

  @override
  void removeListener(VoidCallback listener) {}
}

class _Changes extends ChangeNotifier {
  void notify() => notifyListeners();
}

String tabStatus(AppLocalizations t, StripTab tab) {
  if (tab is LogTab) return t.logsTitle;
  if (tab.waitsForUser) return t.statusWaiting;
  if (tab.reconnectIn case final seconds?) return t.statusReconnecting(seconds);
  if (tab.unread) return t.statusUnread;
  return switch (tab.state) {
    SessionState.connected => t.statusConnected,
    SessionState.connecting => t.statusConnecting,
    SessionState.closed => t.disconnected,
  };
}

Color tabStatusColor(TildeckColors c, StripTab tab) => switch (tab.state) {
  _ when tab.reconnectIn != null => c.brandBright,
  SessionState.connected => c.success,
  SessionState.connecting => c.brandBright,
  SessionState.closed => tab.failed ? c.danger : c.muted,
};

class TabMark extends StatelessWidget {
  const TabMark({super.key, required this.tab, required this.ring, this.size = 20});

  final StripTab tab;
  final Color ring;
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final dot = size * 0.5;
    final picture = switch (tab) {
      TerminalTab(:final session) when session.hostName != null => HostAvatar(
        os: session.os,
        tint: session.tint,
        serial: session.target.protocol == ConnectionProtocol.serial,
        telnet: session.target.protocol == ConnectionProtocol.telnet,
        size: size,
      ),
      TerminalTab() => _tile(c, Icons.terminal_rounded),
      FilesTab() => _tile(c, Icons.folder_rounded),
      DatabasesTab() => _tile(c, Icons.storage_rounded),
      LogTab() => _tile(c, Icons.article_outlined),
      WorkspaceTab() => _tile(c, Icons.grid_view_rounded),
    };
    return SizedBox.square(
      dimension: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          picture,
          if (tab is! LogTab)
            PositionedDirectional(
              end: -dot * 0.3,
              bottom: -dot * 0.3,
              child: Container(
                width: dot,
                height: dot,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: tabStatusColor(c, tab),
                  border: Border.all(color: ring, width: 2),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _tile(TildeckColors c, IconData icon) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(color: c.brand.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(size * 0.28)),
    child: Icon(icon, size: size * 0.65, color: c.brand),
  );
}

class TabTitle extends StatelessWidget {
  const TabTitle({super.key, required this.tab, this.style});

  final StripTab tab;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Text(
    tab.title,
    textDirection: tab.titleIsAddress ? TextDirection.ltr : null,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: style,
  );
}

class TabLabel extends StatelessWidget {
  const TabLabel({super.key, required this.tab, required this.style});

  final StripTab tab;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final program = tab.program;
    if (program == null) return TabTitle(tab: tab, style: style);
    return Text.rich(
      TextSpan(
        style: style,
        children: [
          TextSpan(text: tab.titleIsAddress ? ltr(tab.title) : tab.title),
          TextSpan(
            text: '  ${ltr(program)}',
            style: TextStyle(color: context.colors.muted, fontWeight: FontWeight.w400),
          ),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}

class TabTooltip extends StatelessWidget {
  const TabTooltip({super.key, required this.tab, required this.child});

  final StripTab tab;
  final Widget child;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: [
      tab.titleIsAddress ? ltr(tab.title) : tab.title,
      if (tab.program case final program?) ltr(program),
      if (tab.folder case final folder?) ltr(folder),
    ].join('\n'),
    waitDuration: const Duration(milliseconds: 600),
    triggerMode: TooltipTriggerMode.manual,
    child: child,
  );
}

class TabAttention extends StatelessWidget {
  const TabAttention({super.key, required this.tab});

  final StripTab tab;

  static bool needed(StripTab tab) => tab.waitsForUser || tab.unread;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    if (tab.waitsForUser) {
      return Tooltip(
        message: t.statusWaiting,
        child: Icon(Icons.notifications_active_rounded, key: const ValueKey('tabWaiting'), size: 15, color: c.brand),
      );
    }
    return Tooltip(
      message: t.statusUnread,
      child: Container(
        key: const ValueKey('tabUnread'),
        width: 8,
        height: 8,
        decoration: BoxDecoration(shape: BoxShape.circle, color: c.brand),
      ),
    );
  }
}
