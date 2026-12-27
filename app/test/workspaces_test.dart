import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/hosts_page.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'test_secrets.dart';

/// Real file work finishes outside the fake clock.
Future<void> waitFor(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 1000 && !done(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 20));
  }
  await tester.pumpAndSettle();
}

void main() {
  test('a workspace keeps its hosts in order', () {
    const w = WorkspaceEntry(
      id: 'w',
      name: 'Morning',
      hostIds: ['b', 'a'],
      tabNames: [null, 'logs'],
      splitTabs: [1, 0],
      folders: ['/srv', null],
      commands: [null, 'top'],
    );
    final back = VaultEntry.fromJson('w', w.type, w.dataJson()) as WorkspaceEntry;
    expect(back.name, 'Morning');
    expect(back.hostIds, ['b', 'a']);
    expect(back.tabNames, [null, 'logs']);
    expect(back.splitTabs, [1, 0]);
    expect([back.folders, back.commands], [w.folders, w.commands]);
    final older =
        VaultEntry.fromJson('w', w.type, const {
              'name': 'Morning',
              'host_ids': ['b'],
            })
            as WorkspaceEntry;
    expect([older.folders, older.commands], [isEmpty, isEmpty]);
    expect([older.tabNames, older.splitTabs, older.layout, older.focusMode], [isEmpty, isEmpty, isNull, isFalse]);
  });

  test('a layout that does not fit the hosts of its workspace is left aside', () {
    WorkspaceEntry read(List<Object> panes) =>
        VaultEntry.fromJson('w', WorkspaceEntry.recordType, {
              'name': 'Morning',
              'host_ids': ['a', 'local:cmd'],
              'layout': {
                'axis': 'row',
                'panes': panes,
                'shares': [for (final _ in panes) 1],
              },
              'focus_mode': true,
            })
            as WorkspaceEntry;
    final fits = read([1, 0]);
    expect(fits.layout!.panes, [1, 0]);
    final back = VaultEntry.fromJson('w', fits.type, fits.dataJson()) as WorkspaceEntry;
    expect(back.dataJson(), fits.dataJson());
    expect(WorkspaceEntry.localShellOf(back.hostIds.last), 'cmd');
    expect(read([0, 2]).layout, isNull);
    expect(read([0, 0]).layout, isNull);
  });

  testWidgets('a saved workspace is offered with the hosts; removing it can be undone', (tester) async {
    tester.view.physicalSize = const Size(600, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('tildeck-ws')))!;
    addTearDown(() => dir.delete(recursive: true));
    final vault = (await tester.runAsync(() async {
      final v = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
      await v.load();
      await v.create(testSecret());
      await v.put(HostEntry(id: 'a', name: 'Web', host: 'web.example.com', username: 'ops', password: testSecret()));
      await v.put(HostEntry(id: 'b', name: 'Db', host: 'db.example.com', username: 'ops', password: testSecret()));
      await v.put(const WorkspaceEntry(id: 'w', name: 'Morning', hostIds: ['b', 'gone', 'a']));
      return v;
    }))!;
    final opened = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        home: Scaffold(
          body: HostsPage(
            vault: vault,
            onConnect: (_) {},
            onOpenWorkspace: (workspace) => opened.addAll(workspace.hostIds),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Morning · 3'), findsOneWidget);
    await tester.tap(find.text('Morning · 3'));
    await tester.pumpAndSettle();
    expect(opened, ['b', 'gone', 'a']);

    await tester.tap(find.descendant(of: find.byType(InputChip), matching: find.byTooltip('More')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('deleteWorkspace-w')));
    await waitFor(tester, () => find.text('Undo').evaluate().isNotEmpty);
    expect(vault.workspaces, isEmpty);
    expect(find.text('Morning · 3'), findsNothing);
    await tester.tap(find.text('Undo'));
    await waitFor(tester, () => vault.workspaces.isNotEmpty);
    expect(vault.workspaces.single.hostIds, ['b', 'gone', 'a']);
  });
}
