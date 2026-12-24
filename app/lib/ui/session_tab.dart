import 'package:dartssh2/dartssh2.dart' show SSHClient;
import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/file_browser.dart';
import '../ssh/ssh_connector.dart';
import '../ssh/terminal_session.dart';
import '../theme.dart';
import 'host_avatar.dart';

sealed class SessionTab {
  final panelKey = GlobalKey();

  Listenable get changes;
  String get title;
  bool get titleIsAddress;
  SessionState get state;
  bool get failed;
  int? get reconnectIn => null;
  bool get unread => false;
  bool get waitsForUser => false;
  bool get closingInterrupts;
  bool get open => state != SessionState.closed || reconnectIn != null;

  void dispose();
}

final class TerminalTab extends SessionTab {
  TerminalTab(this.session);

  final TerminalSession session;
  final focus = FocusNode(debugLabel: 'terminal');
  final area = FocusNode(debugLabel: 'terminalArea', canRequestFocus: false, skipTraversal: true);

  @override
  Listenable get changes => session;

  @override
  String get title => session.displayName;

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
  void dispose() {
    session.dispose();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      focus.dispose();
      area.dispose();
    });
  }
}

typedef FilesConnection = ({SSHClient client, VoidCallback release, TerminalSession? sharedWith});
typedef FilesConnector = Future<FilesConnection> Function(FilesTab tab, void Function(SSHClient client) opening);

final class FilesTab extends SessionTab {
  FilesTab({required this.address, required this.terminalTarget, required this._connect, this.hostName, this.origin}) {
    _browser = _newBrowser();
  }

  final String address;
  final String? hostName;
  final TerminalSession? origin;
  final Future<ConnectionTarget?> Function() terminalTarget;
  final FilesConnector _connect;

  late FileBrowser _browser;
  FileBrowser get browser => _browser;

  final _changes = _Changes();
  final _opening = <SSHClient>[];
  FilesConnection? _connection;
  String? _folderToRestore;
  bool _lost = false;
  bool _disposed = false;

  TerminalSession? get sharedWith => _connection?.sharedWith;

  FileBrowser _newBrowser() {
    FilesConnection? mine;
    late final FileBrowser browser;
    browser = FileBrowser(() async {
      final connection = await _connect(this, _opening.add);
      if (_disposed || browser != _browser) {
        connection.release();
        throw const FileProblemException(FileProblem.disconnected);
      }
      mine = _connection = connection;
      connection.client.done.then((_) => _dropped(connection), onError: (_) => _dropped(connection));
      return connection.client.sftp();
    }, onClose: () => mine?.release());
    return browser..addListener(_browserChanged);
  }

  void _dropped(FilesConnection connection) {
    if (_connection != connection || _disposed) return;
    _connection = null;
    _lost = true;
    _changes.notify();
  }

  void _browserChanged() {
    final folder = _folderToRestore;
    if (folder != null && _browser.path != null && !_browser.loading) {
      _folderToRestore = null;
      _browser.open(folder);
    }
    _changes.notify();
  }

  void disconnect() {
    _closeOpening();
    if (_connection case final connection?) {
      connection.release();
      _dropped(connection);
    }
  }

  void _closeOpening() {
    for (final client in _opening) {
      client.close();
    }
    _opening.clear();
  }

  void reconnect() {
    final old = _browser..removeListener(_browserChanged);
    _folderToRestore = old.path;
    _connection = null;
    _lost = false;
    _browser = _newBrowser()
      ..showHidden = old.showHidden
      ..sortBy = old.sortBy;
    _changes.notify();
  }

  @override
  Listenable get changes => _changes;

  @override
  String get title => hostName ?? address;

  @override
  bool get titleIsAddress => hostName == null;

  @override
  SessionState get state => _connection != null
      ? SessionState.connected
      : failed
      ? SessionState.closed
      : SessionState.connecting;

  @override
  bool get failed => _lost || (_connection == null && !_browser.loading && _browser.problem != null);

  @override
  bool get closingInterrupts => _browser.transfers.any((transfer) => !transfer.finished);

  @override
  void dispose() {
    _disposed = true;
    _browser.removeListener(_browserChanged);
    _closeOpening();
  }
}

class _Changes extends ChangeNotifier {
  void notify() => notifyListeners();
}

String tabStatus(AppLocalizations t, SessionTab tab) {
  if (tab.waitsForUser) return t.statusWaiting;
  if (tab.reconnectIn case final seconds?) return t.statusReconnecting(seconds);
  if (tab.unread) return t.statusUnread;
  return switch (tab.state) {
    SessionState.connected => t.statusConnected,
    SessionState.connecting => t.statusConnecting,
    SessionState.closed => t.disconnected,
  };
}

Color tabStatusColor(TildeckColors c, SessionTab tab) => switch (tab.state) {
  _ when tab.reconnectIn != null => c.brandBright,
  SessionState.connected => c.success,
  SessionState.connecting => c.brandBright,
  SessionState.closed => tab.failed ? c.danger : c.muted,
};

class TabMark extends StatelessWidget {
  const TabMark({super.key, required this.tab, required this.ring, this.size = 20});

  final SessionTab tab;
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
    };
    return SizedBox.square(
      dimension: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          picture,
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

  final SessionTab tab;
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

class TabAttention extends StatelessWidget {
  const TabAttention({super.key, required this.tab});

  final SessionTab tab;

  static bool needed(SessionTab tab) => tab.waitsForUser || tab.unread;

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
