import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/mosh/start.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/hosts_page.dart';
import 'package:tildeck/ui/terminal_panel.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';
import 'package:xterm/xterm.dart';

import 'test_secrets.dart';

const moshTarget = ConnectionTarget(host: 'web.example.com', username: 'ops', mosh: true);

class SilentSession extends TerminalSession {
  SilentSession(super.target, this._silence);
  final Duration? _silence;

  @override
  Duration? get silence => _silence;
}

Widget app(Widget child) => MaterialApp(
  theme: buildTheme(Brightness.light),
  localizationsDelegates: const [
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
  ],
  supportedLocales: AppLocalizations.supportedLocales,
  home: child,
);

Future<void> waitFor(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 1000 && !done(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 20));
  }
  await tester.pumpAndSettle();
}

void main() {
  test('a host saved before Mosh opens as it was, and one with Mosh is still SSH to an older version', () {
    const plain = HostEntry(id: 'h', name: 'Web', host: 'web.example.com', username: 'ops');
    final old = {...plain.dataJson()}
      ..remove('mosh')
      ..remove('mosh_command');
    expect(HostEntry.fromJson('h', old).mosh, isFalse);

    const mosh = HostEntry(
      id: 'h',
      name: 'Web',
      host: 'web.example.com',
      username: 'ops',
      mosh: true,
      moshCommand: 'mosh-server new -p 60000:60010',
    );
    expect(mosh.dataJson()['protocol'], 'ssh');
    final read = HostEntry.fromJson('h', mosh.dataJson());
    expect((read.mosh, read.moshCommand), (true, 'mosh-server new -p 60000:60010'));
  });

  test('the arrow keys follow the cursor key mode', () {
    final sent = <String>[];
    final terminal = Terminal(onOutput: sent.add)..keyInput(TerminalKey.arrowUp);
    terminal
      ..write('\x1b[?1h')
      ..keyInput(TerminalKey.arrowUp);
    expect(sent, ['\x1b[A', '\x1bOA']);
  });

  testWidgets('Mosh is turned on in the host editor, with the command and its ports', (tester) async {
    tester.view.physicalSize = const Size(1000, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('tildeck-mosh')))!;
    addTearDown(() => dir.delete(recursive: true));
    final vault = (await tester.runAsync(() async {
      final v = Vault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
      await v.load();
      await v.create(testSecret());
      await v.put(HostEntry(id: 'h1', name: 'Web', host: 'web.example.com', username: 'ops', password: testSecret()));
      return v;
    }))!;
    HostEntry host() => vault.entry<HostEntry>('h1')!;
    Future<void> edit(Future<void> Function() change, bool Function() saved) async {
      await tester.pumpWidget(app(HostEditorPage(key: UniqueKey(), vault: vault, host: host())));
      await tester.pumpAndSettle();
      await change();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('saveHost')));
      await waitFor(tester, saved);
    }

    final field = find.byKey(const ValueKey('moshCommand'));
    await edit(() async {
      expect(field, findsNothing);
      await tester.tap(find.byKey(const ValueKey('mosh')));
      await tester.pumpAndSettle();
      expect(tester.widget<TextFormField>(field).controller!.text, defaultMoshCommand);
    }, () => host().mosh);
    expect(host().moshCommand, isNull);

    const ports = '$defaultMoshCommand -p 60000:60010';
    await edit(() => tester.enterText(field, ports), () => host().moshCommand != null);

    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) {
            context = c;
            return const SizedBox();
          },
        ),
      ),
    );
    final target = (await connectionTargetFor(context, vault, host()))!;
    expect((target.mosh, target.moshCommand), (true, ports));
    expect(target.withStartupCommand('ls').mosh, isTrue);
    expect(target.withoutMosh().mosh, isFalse);
  });

  Future<void> panel(
    WidgetTester tester,
    TerminalSession session, {
    bool phone = false,
    VoidCallback? onPlainSsh,
  }) async {
    addTearDown(session.dispose);
    await tester.pumpWidget(
      app(
        Scaffold(
          body: TerminalPanel(session: session, showKeyBar: phone, onReconnect: () {}, onPlainSsh: onPlainSsh),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('a silent server is told in the status line, and over a phone terminal', (tester) async {
    SilentSession session(Duration? silence) => SilentSession(moshTarget, silence)..state = SessionState.connected;
    await panel(tester, session(null));
    expect(find.textContaining('Mosh'), findsOneWidget);
    expect(find.byKey(const ValueKey('lastContact')), findsNothing);
    await panel(tester, session(const Duration(seconds: 12)));
    expect(find.text('Last contact 12 s ago'), findsOneWidget);
    await panel(tester, session(const Duration(minutes: 5, seconds: 3)), phone: true);
    expect(find.text('Last contact 5 min ago'), findsOneWidget);
    await panel(tester, session(const Duration(hours: 9)), phone: true);
    expect(find.text('Last contact 9 h ago'), findsOneWidget);
  });

  testWidgets('a connection Mosh cannot make offers plain SSH', (tester) async {
    var plain = 0;
    TerminalSession failed(ConnectProblem problem) => TerminalSession(moshTarget)
      ..state = SessionState.closed
      ..problem = problem;
    await panel(tester, failed(ConnectProblem.moshBlocked), onPlainSsh: () => plain++);
    expect(find.textContaining('UDP ports 60000 to 61000'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('plainSsh')));
    expect(plain, 1);
    await panel(tester, failed(ConnectProblem.authFailed), onPlainSsh: () => plain++);
    expect(find.byKey(const ValueKey('plainSsh')), findsNothing);
  });
}
