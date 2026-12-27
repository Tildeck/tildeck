import 'dart:async';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';

import '../vault/models.dart';
import 'reconnection.dart';
import 'ssh_connector.dart';

class ActiveForward {
  ActiveForward(this.rule, this._client, this._forward);

  final PortForwardEntry rule;
  final SSHClient _client;
  final SSHPortForward _forward;

  int get boundPort => _forward.port;

  Future<void> stop() async {
    await _forward.close().timeout(const Duration(seconds: 2), onTimeout: () {});
    _client.close();
  }
}

enum ForwardProblem { connectFailed, portInUse, portNotAllowed, addressNotHere, refusedByServer, failed }

class ForwardException implements Exception {
  const ForwardException(this.problem);
  final ForwardProblem problem;
}

class ForwardCancelled implements Exception {
  const ForwardCancelled();
}

const _portTakenByThisApp = -1;
const _inUse = {98, 10048, _portTakenByThisApp};
const _notAllowed = {13, 10013};
const _notHere = {99, 10049};

ForwardProblem _bindProblem(SocketException error, int port) {
  final code = error.osError?.errorCode;
  if (_inUse.contains(code)) return ForwardProblem.portInUse;
  if (_notAllowed.contains(code)) return port < 1024 ? ForwardProblem.portNotAllowed : ForwardProblem.portInUse;
  final noSuchName = error.message.startsWith('Failed host lookup');
  return _notHere.contains(code) || noSuchName ? ForwardProblem.addressNotHere : ForwardProblem.failed;
}

Future<ActiveForward> startForward(PortForwardEntry rule, SSHClient client) async {
  try {
    final forward = await switch (rule.kind) {
      ForwardKind.local => client.forwardLocalPort(
        rule.destHost,
        rule.destPort,
        bindHost: rule.bindHost,
        bindPort: rule.bindPort,
      ),
      ForwardKind.remote => client.forwardRemotePort(
        rule.destHost,
        rule.destPort,
        bindHost: rule.bindHost,
        bindPort: rule.bindPort,
      ),
      ForwardKind.dynamic => client.forwardDynamic(bindHost: rule.bindHost, bindPort: rule.bindPort),
    };
    return ActiveForward(rule, client, forward);
  } catch (e) {
    if (client.isClosed) throw lostConnection(client);
    throw ForwardException(switch (e) {
      SocketException() => _bindProblem(e, rule.bindPort),
      SSHForwardError() => ForwardProblem.refusedByServer,
      _ => ForwardProblem.failed,
    });
  }
}

typedef RuleConnect = Future<SSHClient> Function({required bool attended});

typedef RuleToRun = ({String id, PortForwardEntry rule, RuleConnect connect});

class _Run {
  _Run(this.id, this.rule, this.connect, {required this.keepTrying});

  final String id;

  final PortForwardEntry rule;
  final RuleConnect connect;

  bool keepTrying;

  SSHClient? client;
  ActiveForward? active;
  late final Reconnection reconnection;
}

class ForwardManager extends ChangeNotifier {
  ForwardManager({this.now = DateTime.now});

  final DateTime Function() now;
  final _runs = <String, _Run>{};
  final _problems = <String, (ForwardProblem, ConnectException?)>{};
  var _disposed = false;

  bool isOn(String id) => _runs.containsKey(id);
  int get running => _runs.length;
  Iterable<String> get runningIds => _runs.keys;
  bool get working => _runs.values.any((run) => run.active != null);
  PortForwardEntry? runningRule(String id) => _runs[id]?.rule;
  ActiveForward? active(String id) => _runs[id]?.active;

  int? retryIn(String id) => _runs[id]?.reconnection.waiting;
  int attemptOf(String id) => _runs[id]?.reconnection.attempt ?? 0;

  ForwardProblem? problemOf(String id) => _problems[id]?.$1;
  ConnectException? causeOf(String id) => _problems[id]?.$2;

  Future<void> start(RuleToRun rule) => startAll([rule]);

  Future<void> startAll(Iterable<RuleToRun> rules, {bool keepTrying = false}) async {
    final runs = [
      for (final rule in rules)
        if (!isOn(rule.id)) _begin(rule, keepTrying: keepTrying),
    ];
    _changed();
    final byHost = <String, List<_Run>>{};
    for (final run in runs) {
      (byHost[run.rule.hostId] ??= []).add(run);
    }
    await Future.wait([
      for (final onHost in byHost.values)
        () async {
          for (final run in onHost) {
            if (_current(run)) await _open(run, attended: true);
          }
        }(),
    ]);
  }

  _Run _begin(RuleToRun toRun, {required bool keepTrying}) {
    final (:id, :rule, :connect) = toRun;
    final run = _runs[id] = _Run(id, rule, connect, keepTrying: keepTrying);
    run.reconnection = Reconnection(
      allowed: () => run.keepTrying,
      again: () {
        _open(run, attended: false);
        _changed();
      },
      changed: _changed,
      now: now,
    );
    _problems.remove(id);
    return run;
  }

  bool _current(_Run run) => _runs[run.id] == run;

  Future<void> _open(_Run run, {required bool attended}) async {
    try {
      final signedIn = run.client;
      final client = signedIn == null || signedIn.isClosed ? await run.connect(attended: attended) : signedIn;
      if (!_current(run)) return client.close();
      run.client = client;
      final active = await startForward(run.rule, client);
      if (!_current(run)) return await active.stop();
      run
        ..active = active
        ..keepTrying = true
        ..reconnection.connected();
      _problems.remove(run.id);
      unawaited(client.done.then((_) => _dropped(run), onError: (_) => _dropped(run)));
    } on ForwardCancelled {
      if (_current(run)) _runs.remove(run.id);
    } on ForwardException catch (e) {
      _failed(run, e.problem);
    } on ConnectException catch (e) {
      _failed(run, ForwardProblem.connectFailed, e);
    } catch (_) {
      _failed(run, ForwardProblem.connectFailed);
    }
    _changed();
  }

  void _dropped(_Run run) {
    if (!_current(run)) return;
    run.active?.stop().ignore();
    run.active = null;
    _failed(run, ForwardProblem.connectFailed, droppedConnection(run.client));
    _changed();
  }

  void _failed(_Run run, ForwardProblem problem, [ConnectException? cause]) {
    if (!_current(run)) return;
    _problems[run.id] = (problem, cause);
    final reconnection = run.reconnection;
    final heldByDroppedConnection = reconnection.attempt > 0 && problem == ForwardProblem.refusedByServer;
    reconnection.lost(
      heldByDroppedConnection ? ConnectProblem.disconnected : cause?.problem,
      repeatable: cause?.repeatable ?? true,
    );
    if (reconnection.waiting != null) return;
    _runs.remove(run.id);
    run.client?.close();
  }

  Future<void> stop(String id) async {
    final run = _runs.remove(id);
    _problems.remove(id);
    run?.reconnection.stop();
    _changed();
    await run?.active?.stop();
    run?.client?.close();
  }

  Future<void> restart(String id, PortForwardEntry rule, {RuleConnect? connect}) async {
    final run = _runs[id];
    if (run == null) return;
    await stop(id);
    await start((id: id, rule: rule, connect: connect ?? run.connect));
  }

  Future<void> stopAll() async {
    await Future.wait([for (final id in _runs.keys.toList()) stop(id)]);
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    stopAll();
    super.dispose();
  }
}
