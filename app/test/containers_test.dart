import 'dart:async';
import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/containers.dart';

import 'fake_usage.dart';

SSHRunResult _answer(int? exitCode, [String output = '']) => SSHRunResult(
  output: utf8.encode(output),
  stdout: utf8.encode(output),
  stderr: Uint8List(0),
  exitCode: exitCode,
  exitSignal: null,
);

void main() {
  test('containers are read from the status that every version of Docker gives', () {
    final found = parseContainers([
      'ok',
      '1d3812b1947c$idEnd|loop|Restarting (1) 1 second ago|""|""|""|"some/image:1"|""',
      'd73d82959523$idEnd|ended|Exited (1) 3 seconds ago|""|""|""|"some/image:1"|""',
      '549946ace657$idEnd|made|Created|""|""|""|"some/image:1"|""',
      '73b6c5242f49$idEnd|hold|Up 3 seconds (Paused)|""|""|""|"some/image:1"|""',
      '1d868576aa21$idEnd|sick|Up 3 seconds (unhealthy)|""|""|""|"some/image:1"|""',
      '8033c10e946f$idEnd|web|Up 4 seconds (healthy)|"shop"|""|""|"some/image:1"|""',
      'aaaabbbbcccc$idEnd|web/db,db|Up About an hour|""|""|""|"some/image:1"|""',
      'ccccbbbbaaaa$idEnd|gone|Removal In Progress|""|""|""|"some/image:1"|""',
      'ddddbbbbaaaa$idEnd|dead|Dead|""|""|""|"some/image:1"|""',
    ]);
    expect(found.map((container) => (container.name, container.state)), [
      ('loop', ContainerState.restarting),
      ('ended', ContainerState.stopped),
      ('made', ContainerState.stopped),
      ('hold', ContainerState.paused),
      ('sick', ContainerState.unhealthy),
      ('web', ContainerState.running),
      ('db', ContainerState.running),
      ('gone', ContainerState.removing),
      ('dead', ContainerState.removing),
    ]);
    expect(found.firstWhere((container) => container.name == 'web').project, 'shop');
  });

  test('a label may hold anything, and a line that is not a container is left out', () {
    final found = parseContainers([
      '385bb0873c7c$idEnd'
          r'|evil|Up 3 seconds|"a|b\nc \u202epermission denied"|""|""|"some/image:1"|""',
      'WARNING: something about the configuration',
      '385bb0873c7c$idEnd'
          r'|$(reboot)|Up 3 seconds|""|""|""|"some/image:1"|""',
      '--help|name|Up 3 seconds|""|""|""|"some/image:1"|""',
      '385bb0873c7c|short|Up 3 seconds|""|""|""|"some/image:1"|""',
      '385bb0873c7c$idEnd|cut|Up 3 seconds|"a',
    ]);
    expect(found.map((container) => (container.name, container.project)), [('evil', 'a|b c permission denied')]);
  });

  test('the CPU of a container is its share of the whole server', () {
    final loads = parseLoads([
      'ok',
      '8033c10e946f$idEnd|150.00%|15.5MiB / 15.36GiB',
      '6558dc0d720b$idEnd|0.00%|424KiB / 15.36GiB',
      'aaaabbbbcccc$idEnd|1.00%|2.5MB / 16GB',
      'ddddbbbbaaaa$idEnd|--|-- / --',
      'cpus 4',
    ]);
    expect(loads, {
      '8033c10e946f$idEnd': (cpu: 0.375, memory: 16252928),
      '6558dc0d720b$idEnd': (cpu: 0.0, memory: 434176),
      'aaaabbbbcccc$idEnd': (cpu: 0.0025, memory: 2500000),
    });
    expect(parseLoads(['8033c10e946f$idEnd|150.00%|1B / 2B', 'cpus sudo: a password is required']).values.single, (
      cpu: null,
      memory: 1,
    ));
  });

  test('a command is one quoted word for every login shell, whatever runs it', () {
    final direct = dockerCommand(DockerAccess.direct, ContainerView.shell.argumentsFor('8033c10e946f$idEnd'));
    expect(direct, startsWith("exec sh -c '"));
    expect(direct, contains(r'exec "$docker" "$@" 2>&1'));
    expect(direct, endsWith("exec -it 8033c10e946f$idEnd sh -c 'command -v bash >/dev/null && exec bash || exec sh'"));
    expect(direct, isNot(anyOf(contains('!'), contains(r'\'), contains('sudo'))));
    expect(
      dockerCommand(DockerAccess.sudo, ['stop', '8033c10e946f$idEnd']),
      allOf(contains(r'exec sudo -n "$docker" "$@"'), endsWith('sh stop 8033c10e946f$idEnd')),
    );
  });

  group('the list', () {
    late FakeUsage source;
    late ContainerMonitor monitor;
    final commands = <String>[];
    var opened = 0;
    Completer<SSHRunResult>? answer;
    final watcher = Object();

    setUp(() {
      source = FakeUsage();
      commands.clear();
      opened = 0;
      answer = null;
      monitor = ContainerMonitor(
        open: () async {
          opened++;
          return source = FakeUsage()
            ..containerAnswer = source.containerAnswer
            ..loadAnswer = source.loadAnswer
            ..gate = source.gate;
        },
        run: (command) {
          commands.add(command);
          return (answer = Completer()).future;
        },
        isShown: () => true,
      );
    });

    testWidgets('has its own channel, only while somebody looks at it', (tester) async {
      await tester.pump(const Duration(seconds: 30));
      expect(opened, 0);
      monitor.watch(watcher);
      await tester.pump();
      expect(monitor.containers, hasLength(6));
      expect(monitor.loads, hasLength(4));
      expect(source.asked, ['containers direct', 'loads direct']);
      await tester.pump(const Duration(seconds: 13));
      expect(source.asked, hasLength(4));
      monitor.unwatch(watcher);
      await tester.pump(const Duration(seconds: 30));
      expect((source.asked.length, source.closed, monitor.containers), (4, true, null));
      monitor.watch(watcher);
      await tester.pump();
      expect((opened, monitor.containers?.length), (2, 6));
      monitor.dispose();
      await tester.pump();
    });

    testWidgets('comes through sudo when Docker refuses the user, also for what is done to it', (tester) async {
      source.containerAnswer = (access) => access == 'sudo'
          ? const ['ok', '8033c10e946f$idEnd|web|Up 3 days|""|""|""|"nginx"|""']
          : const ['failed', 'Got permission denied while trying to connect to the Docker daemon socket'];
      monitor.watch(watcher);
      await tester.pump();
      expect(source.asked, ['containers direct', 'containers sudo', 'loads sudo']);
      await tester.pump(const Duration(seconds: 13));
      expect(source.asked.skip(3), ['containers sudo', 'loads sudo'], reason: 'the way that worked is kept');
      monitor.act(monitor.containers!.single, ContainerAction.restart).ignore();
      expect(commands.single, contains('sudo -n'));
      monitor.dispose();
      await tester.pump();
    });

    testWidgets('does not ask sudo again after it refused, on the whole connection', (tester) async {
      source.containerAnswer = (_) => const ['failed', 'permission denied while trying to connect to the docker API'];
      monitor.watch(watcher);
      await tester.pump();
      expect((monitor.refused, source.closed), (true, true));
      monitor.unwatch(watcher);
      monitor.watch(watcher);
      await tester.pump(const Duration(seconds: 30));
      expect(opened, 1);
      monitor.dispose();
    });

    testWidgets('waits for a Docker that is off behind sudo, and stops when sudo refuses', (tester) async {
      final running = source.containerAnswer;
      const refused = ['failed', 'permission denied while trying to connect to the docker API'];
      const off = ['failed', 'Cannot connect to the Docker daemon.'];
      source.containerAnswer = (access) => access == 'sudo' ? off : refused;
      monitor.watch(watcher);
      await tester.pump();
      expect((monitor.refused, monitor.problem), (false, 'Cannot connect to the Docker daemon.'));
      source.containerAnswer = (access) => access == 'sudo' ? running(access) : refused;
      source.loadAnswer = off;
      await tester.pump(const Duration(seconds: 13));
      await tester.pump(const Duration(seconds: 13));
      expect((monitor.access, monitor.containers?.length), (DockerAccess.sudo, 6));
      expect(source.asked.where((question) => question == 'loads sudo'), hasLength(2));
      source.loadAnswer = const ['failed', "Sorry, user deploy is not allowed to execute '/usr/bin/docker stats'"];
      await tester.pump(const Duration(seconds: 13));
      await tester.pump(const Duration(seconds: 13));
      expect(source.asked.where((question) => question == 'loads sudo'), hasLength(3));
      source.containerAnswer = (_) => const ['failed', 'sudo: a password is required'];
      await tester.pump(const Duration(seconds: 13));
      expect((monitor.refused, source.closed), (true, true));
      monitor.dispose();
    });

    testWidgets('turns to sudo when Docker starts to refuse the user later', (tester) async {
      final running = source.containerAnswer;
      monitor.watch(watcher);
      await tester.pump();
      expect(monitor.access, DockerAccess.direct);
      source.containerAnswer = (access) => access == 'sudo'
          ? running(access)
          : const ['failed', 'permission denied while trying to connect to the docker API'];
      await tester.pump(const Duration(seconds: 13));
      expect((monitor.access, monitor.containers?.length, monitor.problem), (DockerAccess.sudo, 6, null));
      monitor.dispose();
      await tester.pump();
    });

    testWidgets('never asks sudo because of what a container is called', (tester) async {
      source.containerAnswer = (_) => const [
        'ok',
        '8033c10e946f$idEnd|web|Up 3 days|"permission denied while trying to connect"',
      ];
      monitor.watch(watcher);
      await tester.pump();
      expect(source.asked, isNot(contains('containers sudo')));
      monitor.dispose();
      await tester.pump();
    });

    testWidgets('says what Docker says when it is off, and comes back with it', (tester) async {
      final running = source.containerAnswer;
      source.containerAnswer = (_) => const ['failed', 'Cannot connect to the Docker daemon.'];
      monitor.watch(watcher);
      await tester.pump();
      expect(monitor.problem, 'Cannot connect to the Docker daemon.');
      source.containerAnswer = running;
      await tester.pump(const Duration(seconds: 13));
      expect((monitor.problem, monitor.containers?.length), (null, 6));
      monitor.dispose();
      await tester.pump();
    });

    testWidgets('gives up on a Docker that does not answer until it is opened again', (tester) async {
      source.gate = Completer();
      monitor.watch(watcher);
      await tester.pump();
      await tester.pump(const Duration(seconds: 16));
      expect((monitor.problem, source.closed), ('', true));
      await tester.pump(const Duration(minutes: 2));
      expect(opened, 1);
      source.gate = null;
      monitor.unwatch(watcher);
      monitor.watch(watcher);
      await tester.pump();
      expect(monitor.containers, hasLength(6));
      monitor.dispose();
      await tester.pump();
    });

    testWidgets('stops asking for numbers only where a refusal is written down', (tester) async {
      source.loadAnswer = const ['failed', 'Error response from daemon: No such container'];
      monitor.watch(watcher);
      await tester.pump();
      await tester.pump(const Duration(seconds: 13));
      expect(source.asked.where((question) => question == 'loads direct'), hasLength(2));
      expect(monitor.containers, hasLength(6));
      monitor.dispose();
      await tester.pump();
    });

    testWidgets('keeps a container busy until the list that follows, and acts on it once', (tester) async {
      monitor.watch(watcher);
      await tester.pump();
      final web = monitor.containers!.first;
      (ActionOutcome, String)? result;
      monitor.act(web, ContainerAction.stop).then((found) => result = found).ignore();
      expect(monitor.isBusy(web.id), isTrue);
      monitor.act(web, ContainerAction.stop).ignore();
      expect(commands, hasLength(1));
      final before = source.asked.length;
      source.containerAnswer = (_) => ['ok', '${web.id}|${web.name}|Exited (0) 1 second ago|""|""|""|"nginx"|""'];
      answer!.complete(_answer(0));
      await tester.pump();
      expect(result!.$1, ActionOutcome.done);
      expect(source.asked.length, greaterThan(before));
      expect((monitor.isBusy(web.id), monitor.containers!.single.state), (false, ContainerState.stopped));
      monitor.dispose();
      await tester.pump();
    });

    testWidgets('tells a refusal, a missing answer, and a full connection apart', (tester) async {
      monitor.watch(watcher);
      await tester.pump();
      final web = monitor.containers!.first;
      Future<(ActionOutcome, String)> after(void Function() finish) async {
        (ActionOutcome, String)? result;
        monitor.act(web, ContainerAction.start).then((found) => result = found).ignore();
        finish();
        await tester.pump();
        await tester.pump();
        return result!;
      }

      expect(
        await after(() => answer!.complete(_answer(1, 'Error response from daemon: port is already allocated\n'))),
        (ActionOutcome.failed, 'port is already allocated'),
      );
      expect((await after(() => answer!.complete(_answer(null)))).$1, ActionOutcome.unknown);
      expect((await after(() => answer!.completeError(StateError('closed')))).$1, ActionOutcome.unknown);
      expect(
        (await after(() => answer!.completeError(SSHChannelOpenError(2, 'open failed')))).$1,
        ActionOutcome.noChannel,
      );
      expect(monitor.isBusy(web.id), isFalse);
      monitor.dispose();
      await tester.pump();
    });
  });
}
