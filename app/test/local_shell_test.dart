import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/local/local_shell.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/hosts_page.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'test_secrets.dart';

void main() {
  group('shells on Windows', () {
    List<LocalShell> find(
      Map<String, String> env,
      Set<String> files, {
      List<String> distributions = const ['Ubuntu'],
    }) => findLocalShells(windows: true, environment: env, exists: files.contains, distributions: () => distributions);

    test('PowerShell 7 from PATH first, then Windows PowerShell, Command Prompt, and WSL', () {
      final shells = find(
        {
          'SystemRoot': r'C:\Windows',
          'Path': r'C:\Tools;C:\Program Files\PowerShell\7\',
          'ComSpec': r'C:\Windows\system32\cmd.exe',
        },
        {
          r'C:\Program Files\PowerShell\7\pwsh.exe',
          r'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe',
          r'C:\Windows\system32\cmd.exe',
          r'C:\Windows\System32\wsl.exe',
        },
      );
      expect(shells.map((s) => s.kind), [
        LocalShellKind.pwsh,
        LocalShellKind.windowsPowerShell,
        LocalShellKind.cmd,
        LocalShellKind.wsl,
      ]);
      expect(shells.first.executable, r'C:\Program Files\PowerShell\7\pwsh.exe');
      expect(shells[2].executable, r'C:\Windows\system32\cmd.exe', reason: 'ComSpec, in any letter case');
    });

    test('PowerShell 7 outside PATH is found where it installs; what is missing is left out', () {
      final shells = find(
        {'SYSTEMROOT': r'D:\Win', 'ProgramFiles': r'D:\Programs'},
        {r'D:\Programs\PowerShell\7\pwsh.exe', r'D:\Win\System32\cmd.exe'},
      );
      expect(shells.map((s) => s.executable), [r'D:\Programs\PowerShell\7\pwsh.exe', r'D:\Win\System32\cmd.exe']);
    });
  });

  test(
    'Git Bash is found beside git in PATH or where it installs, and every WSL distribution is a shell of its own',
    () {
      const wsl = r'C:\Windows\System32\wsl.exe';
      List<LocalShell> find(Map<String, String> env, Set<String> files) => findLocalShells(
        windows: true,
        environment: env,
        exists: files.contains,
        distributions: () => ['Ubuntu', 'docker-desktop', 'Debian'],
      );
      final beside = find({'Path': r'E:\Git\cmd'}, {r'E:\Git\cmd\git.exe', r'E:\Git\cmd\..\bin\bash.exe', wsl});
      expect([for (final shell in beside) shell.id], ['gitBash', 'wsl:Ubuntu', 'wsl:Debian']);
      expect(beside.last.arguments, ['-d', 'Debian']);
      final installed = find({'LocalAppData': r'C:\Me'}, {r'C:\Me\Programs\Git\bin\bash.exe'});
      expect(installed.single.executable, r'C:\Me\Programs\Git\bin\bash.exe');
    },
  );

  test('the chosen shell comes first, with the program of its own path, and one that is gone gives way', () {
    const found = [LocalShell(LocalShellKind.pwsh, 'pwsh.exe'), LocalShell(LocalShellKind.cmd, 'cmd.exe')];
    List<String> ids(DeviceSettings settings) => [for (final shell in shellsFor(settings, found)) shell.id];
    expect(ids(const DeviceSettings()), ['pwsh', 'cmd']);
    expect(ids(const DeviceSettings(localShell: 'cmd')), ['cmd', 'pwsh']);
    expect(ids(const DeviceSettings(localShell: 'wsl:Gone')), ['pwsh', 'cmd']);
    const own = DeviceSettings(
      localShell: 'custom',
      localShellProgram: r'C:\nu\nu.exe',
      localShellArguments: r'--config "C:\My Files\nu.toml" -l',
    );
    expect(shellsFor(DeviceSettings.fromJson(own.toJson()), found).first.arguments, [
      '--config',
      r'C:\My Files\nu.toml',
      '-l',
    ]);
    expect(DeviceSettings.fromJson(own.toJson()), own);
  });

  test('a program path pasted with the quotes that Windows copies around it still starts', () {
    const settings = DeviceSettings(localShell: 'custom', localShellProgram: r'"C:\My Tools\nu.exe"');
    expect(shellsFor(settings, const []).single.executable, r'C:\My Tools\nu.exe');
  });

  test('elsewhere, the login shell, or sh', () {
    final bash = findLocalShells(windows: false, environment: {'SHELL': '/bin/zsh'}, exists: (p) => p == '/bin/zsh');
    expect(bash.single.executable, '/bin/zsh');
    expect(bash.single.arguments, ['-l']);
    expect(findLocalShells(windows: false, environment: const {}, exists: (_) => false).single.executable, '/bin/sh');
  });

  testWidgets('the hosts screen opens a local terminal with the chosen shell', (tester) async {
    final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('tildeck-local')))!;
    addTearDown(() => dir.delete(recursive: true));
    final vault = (await tester.runAsync(() async {
      final v = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
      await v.load();
      await v.create(testSecret());
      return v;
    }))!;
    Widget page(List<LocalShell>? shells, void Function(ConnectionTarget) onConnect) => MaterialApp(
      theme: buildTheme(Brightness.light),
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: HostsPage(vault: vault, onConnect: onConnect, localShells: shells),
      ),
    );

    // On a phone there is no local terminal.
    await tester.pumpWidget(page(null, (_) {}));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('openLocalTerminal')), findsNothing);

    ConnectionTarget? opened;
    await tester.pumpWidget(
      page(const [
        LocalShell(LocalShellKind.windowsPowerShell, r'C:\ps.exe'),
        LocalShell(LocalShellKind.cmd, r'C:\cmd.exe'),
      ], (t) => opened = t),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('openLocalTerminal')));
    expect(opened?.localShell?.executable, r'C:\ps.exe', reason: 'the first one opens at once');
    await tester.tap(find.byKey(const ValueKey('chooseLocalTerminal')));
    await tester.pumpAndSettle();
    expect(find.text('Windows PowerShell'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('localShell-cmd')));
    await tester.pumpAndSettle();
    expect(opened?.protocol, ConnectionProtocol.local);
    expect(opened?.localShell?.executable, r'C:\cmd.exe');
    expect(opened?.label, 'Command Prompt');
  });
}
