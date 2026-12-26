import 'package:flutter/foundation.dart';

import 'ssh_connector.dart' show ConnectProblem;

enum LogStep {
  connecting,
  throughProxy,
  throughRelay,
  throughJump,
  connected,
  oldAlgorithmsAllowed,
  serverVersion,
  keyExchange,
  hostKeyAlgorithm,
  cipher,
  integrity,
  hostKey,
  hostKeyKnown,
  hostKeyAsked,
  hostKeyTrusted,
  hostKeyRefused,
  trySavedPassword,
  tryKey,
  tryQuestions,
  confirmKey,
  refused,
  partlyAccepted,
  signedIn,
  moshStarting,
  moshWaiting,
  shellOpen,
  failed,
}

class LogEntry {
  const LogEntry({required this.at, required this.server, required this.step, this.detail = '', this.problem});

  final Duration at;
  final String server;
  final LogStep step;
  final String detail;
  final ConnectProblem? problem;
}

class ConnectionLog extends ChangeNotifier {
  final _clock = Stopwatch()..start();
  final _entries = <LogEntry>[];

  List<LogEntry> get entries => List.unmodifiable(_entries);

  bool get interactive => has(LogStep.hostKeyAsked) || has(LogStep.tryQuestions) || signedByExternalKey;

  bool get signedByExternalKey => has(LogStep.confirmKey);

  bool has(LogStep step) => _entries.any((e) => e.step == step);

  void add(String server, LogStep step, [String detail = '']) =>
      _add(LogEntry(at: _clock.elapsed, server: server, step: step, detail: detail));

  void fail(String server, ConnectProblem problem, [String? detail]) {
    if (has(LogStep.failed)) return;
    _add(LogEntry(at: _clock.elapsed, server: server, step: LogStep.failed, detail: detail ?? '', problem: problem));
  }

  void _add(LogEntry entry) {
    _entries.add(entry);
    notifyListeners();
  }
}

enum LoginMethod { none, password, publicKey, keyboardInteractive }

class HandshakeWatch {
  HandshakeWatch(this._log, this._server, this._identities);

  final ConnectionLog _log;
  final String _server;
  final List<String> _identities;

  var _method = LoginMethod.none;
  var _nextIdentity = 0;
  var _refusalPending = false;
  var _over = false;

  bool triedToSignIn = false;

  static final _algorithm = RegExp(r'^SSHTransport\._(\w+)Type: (?:\w+\()?([^()]+)\)?$');
  static final _version = RegExp(r'^SSHTransport\._remoteVersion = "(.*)"$');

  void finished() => _over = true;

  void onDebug(String? message) {
    if (_over || message == null) return;
    if (_version.firstMatch(message) case final match?) return _log.add(_server, LogStep.serverVersion, match[1]!);
    if (_algorithm.firstMatch(message) case final match?) return _agreed(match[1]!, match[2]!);
    if (message.startsWith('_currentAuthMethod = ')) {
      final name = message.split('.').last;
      _method = LoginMethod.values.asNameMap()[name] ?? LoginMethod.none;
      triedToSignIn = triedToSignIn || _method != LoginMethod.none;
      if (_method == LoginMethod.password) _log.add(_server, LogStep.trySavedPassword);
      if (_method == LoginMethod.keyboardInteractive) _log.add(_server, LogStep.tryQuestions);
      return;
    }
    if (message == 'SSHClient._authWithPublicKey') {
      if (_nextIdentity < _identities.length) _log.add(_server, LogStep.tryKey, _identities[_nextIdentity++]);
      return;
    }
    if (message.startsWith('Authentication partially succeeded')) {
      _nextIdentity = 0;
      _refusalPending = false;
      _log.add(_server, LogStep.partlyAccepted);
      _method = LoginMethod.none;
      return;
    }
    if (message == 'SSHClient._handleUserauthFailure') _refusalPending = _method != LoginMethod.none;
    if (message == 'SSHClient._tryNextAuthenticationMethod' && _refusalPending) {
      _refusalPending = false;
      _log.add(_server, LogStep.refused);
    }
  }

  void _agreed(String what, String name) {
    if (name == 'null') return;
    final step = switch (what) {
      'kex' => LogStep.keyExchange,
      'hostkey' => LogStep.hostKeyAlgorithm,
      'clientCipher' => LogStep.cipher,
      'clientMac' => LogStep.integrity,
      _ => null,
    };
    if (step != null) _log.add(_server, step, name);
  }
}
