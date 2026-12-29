import 'dart:async';
import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';

import '../database/database_kind.dart';
import '../vault/outside_text.dart';
import 'server_monitor.dart';
import 'shell_quote.dart';

enum DockerAccess { direct, sudo }

const pathWithDocker = r'PATH=$PATH:/usr/local/bin:/snap/bin';

String dockerCommand(DockerAccess access, List<String> arguments) {
  final asRoot = access == DockerAccess.sudo ? 'sudo -n ' : '';
  final words = arguments.map(quoteForShell).join(' ');
  return "exec sh -c '$pathWithDocker; docker=\$(command -v docker) && exec $asRoot\"\$docker\" \"\$@\" 2>&1' sh $words";
}

enum ContainerView {
  logs,
  shell;

  List<String> argumentsFor(String id) => switch (this) {
    logs => ['logs', '--follow', '--tail', '500', id],
    shell => ['exec', '-it', id, 'sh', '-c', 'command -v bash >/dev/null && exec bash || exec sh'],
  };
}

enum ContainerState { running, unhealthy, paused, restarting, stopped, removing }

enum ContainerAction { start, stop, restart }

typedef ServerContainer = ({
  String id,
  String name,
  String project,
  String service,
  String number,
  DatabaseKind? database,
  ContainerState state,
});
typedef ContainerLoad = ({double? cpu, int memory});

const containerList = ['ps', '-a', '--no-trunc', '--format', containerFormat];

const containerFormat =
    '{{.ID}}|{{.Names}}|{{.Status}}|{{json (.Label "com.docker.compose.project")}}'
    '|{{json (.Label "com.docker.compose.service")}}|{{json (.Label "com.docker.compose.container-number")}}'
    '|{{json .Image}}|{{json .Ports}}';

const _jsonText = r'"(?:[^"\\]|\\.)*"';
final _container = RegExp('^([0-9a-f]{64})\\|([^|]+)\\|([^|]*)((?:\\|$_jsonText){5})\$');
final _texts = RegExp(_jsonText);
final _containerName = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.-]*$');

List<ServerContainer> parseContainers(List<String> lines) => [
  for (final line in lines)
    if (_container.firstMatch(line) case final found?)
      if (found[2]!.split(',').where(_containerName.hasMatch).firstOrNull case final name?)
        if ([for (final text in _texts.allMatches(found[4]!)) _textOf(text[0]!)] case [
          final project,
          final service,
          final number,
          final image,
          final ports,
        ])
          (
            id: found[1]!,
            name: name,
            project: project,
            service: service,
            number: number,
            database: DatabaseKind.ofContainer(image: image, ports: ports),
            state: _stateOf(found[3]!),
          ),
];

String _textOf(String json) {
  try {
    return withoutControls(jsonDecode(json) as String);
  } on FormatException {
    return '';
  }
}

ContainerState _stateOf(String status) => switch (status) {
  _ when status.endsWith('(Paused)') => ContainerState.paused,
  _ when status.endsWith('(unhealthy)') => ContainerState.unhealthy,
  _ when status.startsWith('Up') => ContainerState.running,
  _ when status.startsWith('Restarting') => ContainerState.restarting,
  _ when status.startsWith('Dead') || status.startsWith('Removal') => ContainerState.removing,
  _ => ContainerState.stopped,
};

final _load = RegExp(r'^([0-9a-f]{64})\|([\d.]+)%\|([\d.]+) ?([kKMGT]?)(i?)B');
final _processors = RegExp(r'^cpus (\d+)$');

Map<String, ContainerLoad> parseLoads(List<String> lines) {
  final processors = lines.map(_processors.firstMatch).nonNulls.map((found) => int.parse(found[1]!)).firstOrNull ?? 0;
  return {
    for (final line in lines)
      if (_load.firstMatch(line) case final found?)
        if ((double.tryParse(found[2]!), double.tryParse(found[3]!)) case (final cpu?, final memory?))
          found[1]!: (
            cpu: processors > 0 ? (cpu / 100 / processors).clamp(0.0, 1.0) : null,
            memory: (memory * _unit(found[4]!, binary: found[5]!.isNotEmpty)).round(),
          ),
  };
}

double _unit(String prefix, {required bool binary}) {
  var unit = 1.0;
  for (var i = 0; i < ' KMGT'.indexOf(prefix.isEmpty ? ' ' : prefix.toUpperCase()); i++) {
    unit *= binary ? 1024 : 1000;
  }
  return unit;
}

const _notAllowed = 'permission denied while trying to connect';
final _fromDocker = RegExp('daemon|docker API');

bool dockerRefused(Iterable<String> failure) => failure.any((line) => line.contains(_notAllowed));

bool sudoRefused(Iterable<String> failure) => dockerRefused(failure) || !failure.any(_fromDocker.hasMatch);

enum ActionOutcome { done, failed, noChannel, unknown }

class ContainerMonitor extends ChangeNotifier {
  ContainerMonitor({required this.open, required this.run, required this.isShown});

  final Future<UsageSource?> Function() open;
  final Future<SSHRunResult> Function(String command) run;
  final bool Function() isShown;

  static const _every = Duration(seconds: 12);
  static const _patience = Duration(seconds: 15);

  final _watchers = <Object>{};
  var _following = 0;
  var _disposed = false;
  UsageSource? _source;
  Completer<void>? _pause;

  DockerAccess get access => _access;
  var _access = DockerAccess.direct;
  var _readsLoads = true;

  List<ServerContainer>? containers;
  Map<String, ContainerLoad> loads = const {};
  bool refused = false;
  String? problem;

  final _acting = <String>{};
  final _acted = <String>{};

  bool isBusy(String id) => _acting.contains(id) || _acted.contains(id);

  void watch(Object watcher) {
    if (_watchers.isEmpty && !refused) unawaited(_follow(++_following));
    _watchers.add(watcher);
  }

  void unwatch(Object watcher) {
    _watchers.remove(watcher);
    if (_watchers.isEmpty) _stop();
  }

  void shownAgain() => _wake();

  void _wake() {
    final pause = _pause;
    if (pause != null && !pause.isCompleted) pause.complete();
  }

  void _stop() {
    _following++;
    _wake();
    _source?.close().ignore();
    _source = null;
    containers = null;
    loads = const {};
    problem = null;
  }

  Future<void> _follow(int following) async {
    bool isCurrent() => following == _following;
    try {
      final source = await open();
      if (source == null) throw const UsageEnded();
      if (!isCurrent()) return await source.close();
      _source = source;
      _readsLoads = true;
      while (isCurrent()) {
        if (isShown()) {
          await _readContainers(source, isCurrent);
          if (isCurrent() && refused) return _stop();
          if (isCurrent() && _readsLoads && containers != null) await _readLoads(source, isCurrent);
        }
        if (!isCurrent()) return;
        final pause = _pause = Completer<void>();
        final next = Timer(_every, _wake);
        await pause.future;
        next.cancel();
      }
    } catch (_) {
      if (!isCurrent()) return;
      _stop();
      problem = '';
      _changed();
    }
  }

  Future<List<String>> _ask(UsageSource source, String question, DockerAccess access) =>
      source.ask('$question ${access.name}').timeout(_patience);

  Future<void> _readContainers(UsageSource source, bool Function() isCurrent) async {
    final settled = {..._acted};
    var access = this.access;
    var answer = await _ask(source, 'containers', access);
    if (access == DockerAccess.direct && _failed(answer) && dockerRefused(answer)) {
      access = DockerAccess.sudo;
      answer = await _ask(source, 'containers', access);
    }
    if (!isCurrent()) return;
    refused = access == DockerAccess.sudo && _failed(answer) && sudoRefused(answer);
    _acted.removeAll(settled);
    if (_failed(answer)) {
      containers = null;
      problem = refused ? null : dockerMessage(answer.skip(1));
    } else {
      _access = access;
      problem = null;
      containers = parseContainers(answer);
    }
    _changed();
  }

  Future<void> _readLoads(UsageSource source, bool Function() isCurrent) async {
    final answer = await _ask(source, 'loads', access);
    if (!isCurrent()) return;
    if (_failed(answer)) {
      loads = const {};
      _readsLoads = access == DockerAccess.direct || !sudoRefused(answer);
    } else {
      loads = parseLoads(answer);
    }
    _changed();
  }

  bool _failed(List<String> answer) => answer.firstOrNull != 'ok';

  Future<(ActionOutcome, String)> act(ServerContainer container, ContainerAction action) async {
    if (isBusy(container.id)) return (ActionOutcome.done, '');
    _acting.add(container.id);
    _changed();
    try {
      final result = await run(dockerCommand(access, [action.name, container.id]));
      return switch (result.exitCode) {
        0 => (ActionOutcome.done, ''),
        null => (ActionOutcome.unknown, ''),
        _ => (
          ActionOutcome.failed,
          dockerMessage(const LineSplitter().convert(utf8.decode(result.output, allowMalformed: true))),
        ),
      };
    } on SSHChannelOpenError {
      return (ActionOutcome.noChannel, '');
    } catch (_) {
      return (ActionOutcome.unknown, '');
    } finally {
      _acting.remove(container.id);
      if (_source != null) _acted.add(container.id);
      _wake();
      _changed();
    }
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _stop();
    super.dispose();
  }
}

String dockerMessage(Iterable<String> lines) => withoutControls(
  lines.map((line) => line.trim()).where((line) => line.isNotEmpty).firstOrNull ?? '',
).replaceFirst('Error response from daemon: ', '');
