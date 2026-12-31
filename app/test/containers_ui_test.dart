import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/ssh/containers.dart';
import 'package:tildeck/ssh/server_monitor.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/server_usage_view.dart';

import 'fake_usage.dart';

const _target = ConnectionTarget(host: 'web.test', port: 22, username: 'ops', protocol: ConnectionProtocol.ssh);

Finder _key(String name) => find.byKey(ValueKey(name));

void main() {
  late FakeUsage source;
  late UsageSession session;
  final commands = <String>[], opened = <(String, ContainerView)>[];
  var exitCode = 0, output = '';

  Future<void> show(
    WidgetTester tester, {
    String locale = 'en',
    double width = 320,
    bool docker = true,
    void Function(FakeUsage source)? as,
  }) async {
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    commands.clear();
    opened.clear();
    (exitCode, output) = (0, '');
    source = FakeUsage();
    as?.call(source);
    session = UsageSession(_target)..monitor = ServerMonitor(FakeUsage(), isShown: () => true);
    if (docker) {
      session.docker = ContainerMonitor(
        open: () async => source,
        run: (command) async {
          commands.add(command);
          final bytes = utf8.encode(output);
          return SSHRunResult(output: bytes, stdout: bytes, stderr: Uint8List(0), exitCode: exitCode, exitSignal: null);
        },
        isShown: () => true,
      );
    }
    addTearDown(session.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        locale: Locale(locale),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: ServerUsage(
            session: session,
            onDatabase: (_) {},
            onFiles: (_) {},
            onContainer: (container, view) => opened.add((container.name, view)),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    if (!docker) return;
    await tester.tap(find.text(lookupAppLocalizations(Locale(locale)).containersTitle));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 100));
  }

  Future<void> close(WidgetTester tester) async {
    session.monitor?.dispose();
    session.docker?.dispose();
    await tester.pumpWidget(const SizedBox());
  }

  Future<void> choose(WidgetTester tester, String container, String action) async {
    await tester.tap(_key('containerActions-$container'));
    await tester.pumpAndSettle();
    await tester.tap(_key(action));
    await tester.pumpAndSettle();
  }

  for (final locale in ['en', 'he']) {
    testWidgets('containers stand under their projects and fit the narrowest panel, $locale', (tester) async {
      await show(tester, locale: locale, width: 280);
      double top(String name) => tester.getTopLeft(find.textContaining(name)).dy;
      expect(top('traefik'), lessThan(top('monitoring')), reason: 'what has no project comes first');
      expect(top('monitoring'), lessThan(top('backup')));
      expect(top('grafana'), lessThan(top('shop-db-1')));
      expect(find.text('4.6%'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await close(tester);
    });
  }

  testWidgets('a server without Docker has no such part', (tester) async {
    await show(tester, docker: false);
    expect(find.text('Containers'), findsNothing);
    await close(tester);
  });

  testWidgets('each state offers only what fits it', (tester) async {
    await show(tester);
    Future<Set<String>> actionsOf(String container) async {
      await tester.tap(_key('containerActions-$container'));
      await tester.pumpAndSettle();
      final shown = {
        for (final action in ['Logs', 'Terminal', 'Restart', 'Stop', 'Start'])
          if (_key('container$action').evaluate().isNotEmpty) action,
      };
      await tester.tapAt(const Offset(5, 895));
      await tester.pumpAndSettle();
      return shown;
    }

    expect(await actionsOf('traefik'), {'Logs', 'Terminal', 'Restart', 'Stop'});
    expect(await actionsOf('grafana'), {'Logs', 'Terminal', 'Restart', 'Stop'});
    expect(await actionsOf('shop-worker-1'), {'Logs', 'Restart', 'Stop'});
    expect(await actionsOf('backup'), {'Logs', 'Start'});
    await close(tester);
  });

  testWidgets('stop and restart ask first, start does not', (tester) async {
    await show(tester);
    await choose(tester, 'traefik', 'containerStop');
    expect(find.textContaining('traefik'), findsNWidgets(2));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(commands, isEmpty);
    await choose(tester, 'traefik', 'containerRestart');
    await tester.tap(_key('confirmContainerAction'));
    await tester.pumpAndSettle();
    expect(commands.single, endsWith('sh restart 6558dc0d720b$idEnd'));
    (exitCode, output) = (1, 'Error response from daemon: port is already allocated');
    await choose(tester, 'backup', 'containerStart');
    expect(commands.last, endsWith('sh start 549946ace657$idEnd'));
    expect(find.textContaining('port is already allocated'), findsOneWidget);
    await close(tester);
  });

  testWidgets('logs and a terminal are opened for the container itself', (tester) async {
    await show(tester);
    await choose(tester, 'shop-web-1', 'containerLogs');
    await choose(tester, 'shop-web-1', 'containerTerminal');
    expect(opened, [('shop-web-1', ContainerView.logs), ('shop-web-1', ContainerView.shell)]);
    await close(tester);
  });

  testWidgets('says why there is no list', (tester) async {
    await show(
      tester,
      as: (source) => source.containerAnswer = (_) => const ['failed', 'permission denied while trying to connect'],
    );
    expect(find.textContaining('may not use Docker'), findsOneWidget);
    await close(tester);
    await show(tester, as: (source) => source.containerAnswer = (_) => const ['failed', 'Cannot connect']);
    expect(find.textContaining('Cannot connect'), findsOneWidget);
    await close(tester);
    await show(tester, as: (source) => source.containerAnswer = (_) => const ['ok']);
    expect(find.text('No containers'), findsOneWidget);
    await close(tester);
  });
}
