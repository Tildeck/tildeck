import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ui/host_editor_page.dart';
import 'package:tildeck/vault/models.dart';

import 'hosts_support.dart';
import 'test_secrets.dart';

void main() {
  const pause = Duration(milliseconds: 600);

  Future<void> openEditor(WidgetTester tester, String id) async {
    await tester.tapKey('hostMenu-$id');
    await tester.tapKey('hostEdit');
  }

  Future<void> goBack(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  testWidgets('on the desktop edits are saved as you type, and undone together', (tester) async {
    final vault = await tester.vaultWith([sampleHost('web')]);
    await tester.showHosts(vault);
    await openEditor(tester, 'web');
    await tester.type('hostName', 'Front end');
    await tester.type('host', 'front.example.com');
    await tester.pump(pause);
    await tester.saved();
    HostEntry web() => vault.entry<HostEntry>('web')!;
    expect((web().name, web().host), ('Front end', 'front.example.com'));
    await tester.type('host', '');
    await tester.pump(pause);
    await tester.saved();
    expect(web().host, 'front.example.com', reason: 'an invalid form is not saved');
    await tester.tapKey('undoChanges');
    expect((web().name, web().host), ('web', 'web.example.com'));
  });

  testWidgets('opening another host keeps the edits of the first', (tester) async {
    final vault = await tester.vaultWith([sampleHost('web'), sampleHost('db')]);
    await tester.showHosts(vault);
    await openEditor(tester, 'web');
    await tester.type('hostName', 'Front end');
    await openEditor(tester, 'db');
    expect(vault.entry<HostEntry>('web')!.name, 'Front end');
    await tester.type('host', '');
    await openEditor(tester, 'web');
    expect(byKey('discardDraft'), findsOneWidget, reason: 'the unfinished edit is not dropped silently');
    await tester.tapKey('keepEditing');
    expect(tester.widget<TextFormField>(byKey('hostName')).controller!.text, 'db');
  });

  testWidgets('a new host needs only an address, and an unfinished one is there on return', (tester) async {
    final vault = await tester.vaultWith([sampleHost('web')]);
    await tester.showHosts(vault);
    await tester.tapKey('addHost');
    await tester.type('hostName', 'Half done');
    await tester.pumpWidget(const SizedBox());
    await tester.showHosts(vault);
    expect(vault.hosts, hasLength(1));
    expect(tester.widget<TextFormField>(byKey('hostName')).controller!.text, 'Half done');
    await tester.type('host', '10.0.0.7');
    await tester.tapKey('saveHost');
    expect(vault.hosts.map((h) => (h.name, h.host)), contains(('Half done', '10.0.0.7')));
  });

  testWidgets('an unfinished host does not outlive the vault it was typed in', (tester) async {
    final vault = await tester.vaultWith([]);
    await tester.showHosts(vault);
    await tester.tapKey('addHost');
    await tester.type('hostName', 'Half done');
    await tester.pumpWidget(const SizedBox());
    expect(unfinishedHost(vault), isNotNull);
    await tester.runAsync(vault.erase);
    expect(unfinishedHost(vault), isNull);
  });

  testWidgets('a pasted ssh command fills the address, port and user', (tester) async {
    final vault = await tester.vaultWith([]);
    await tester.showHosts(vault);
    await tester.tapKey('addHost');
    await tester.type('host', 'ssh deploy@web.example.com -p 2200');
    await tester.tapKey('saveHost');
    final host = vault.hosts.single;
    expect((host.name, host.host, host.port, host.username), ('web.example.com', 'web.example.com', 2200, 'deploy'));
  });

  testWidgets('leaving the editor on the phone asks before dropping changes', (tester) async {
    final vault = await tester.vaultWith([sampleHost('web')]);
    await tester.showHosts(vault, desktop: false);
    await openEditor(tester, 'web');
    await goBack(tester);
    expect(byKey('hostName'), findsNothing, reason: 'nothing changed, nothing to ask');

    await openEditor(tester, 'web');
    await tester.type('hostName', 'Front end');
    await goBack(tester);
    await tester.tapKey('keepEditing');
    expect(byKey('hostName'), findsOneWidget);
    await goBack(tester);
    await tester.tapKey('discardDraft');
    expect((byKey('hostName').evaluate().isEmpty, vault.entry<HostEntry>('web')!.name), (true, 'web'));

    await openEditor(tester, 'web');
    await tester.type('hostName', 'Front end');
    await goBack(tester);
    await tester.tapKey('saveDraft');
    expect(vault.entry<HostEntry>('web')!.name, 'Front end');
  });

  testWidgets('locking the vault saves a valid draft that is still open', (tester) async {
    final password = testSecret();
    final vault = (await tester.runAsync(() => newVault([sampleHost('web')], password: password)))!;
    await tester.showHosts(vault, desktop: false);
    await openEditor(tester, 'web');
    await tester.type('hostName', 'Front end');
    vault.lock();
    await tester.saved();
    await tester.runAsync(() => vault.unlock(password));
    expect(vault.entry<HostEntry>('web')!.name, 'Front end');
  });

  testWidgets('the editor says what comes from the group, and a host can refuse it', (tester) async {
    tester.window(phoneScreen);
    final vault = await tester.vaultWith([
      sampleHost('jump'),
      const GroupEntry(id: 'g', name: 'Office', username: 'office', port: 2200, jumpHostId: 'jump'),
      const HostEntry(id: 'web', name: 'web', group: 'Office', host: 'web.example.com', username: ''),
    ]);
    await tester.pumpWidget(localized(HostEditorPage(vault: vault, host: vault.entry<HostEntry>('web'))));
    await tester.pumpAndSettle();
    expect(find.text('Empty uses office, from the group Office.'), findsOneWidget);
    expect(find.text('From Office'), findsOneWidget);
    await tester.openPart('part-route');
    expect(find.text('jump (from Office)'), findsOneWidget);
    await tester.choose('jumpHost', 'Directly');
    await tester.tapKey('saveHost');
    expect(vault.entry<HostEntry>('web')!.noJumpHost, isTrue);
  });

  testWidgets('jump hosts are added, reordered and removed', (tester) async {
    tester.window(phoneScreen);
    final vault = await tester.vaultWith([
      for (final id in ['a', 'b', 'c', 'web']) sampleHost(id),
    ]);
    await tester.pumpWidget(localized(HostEditorPage(vault: vault, host: vault.entry<HostEntry>('web'))));
    await tester.pumpAndSettle();
    await tester.openPart('part-route');
    await tester.choose('jumpHost', 'a');
    await tester.choose('addJumpHost', 'b');
    await tester.choose('addJumpHost', 'c');
    await tester.tapKey('jumpHopUp-c');
    await tester.tapKey('jumpHopRemove-a');
    await tester.tapKey('saveHost');
    expect(vault.entry<HostEntry>('web')!.jumpHostIds, ['c', 'b']);
  });

  testWidgets('Telnet is added beside SSH with its own port and user', (tester) async {
    tester.window(phoneScreen);
    final vault = await tester.vaultWith([sampleHost('switch')]);
    await tester.pumpWidget(localized(HostEditorPage(vault: vault, host: vault.entry<HostEntry>('switch'))));
    await tester.pumpAndSettle();
    await tester.openPart('part-protocol');
    await tester.tapKey('alsoTelnet');
    await tester.type('telnetPort', '2023');
    await tester.type('telnetUsername', 'admin');
    await tester.tapKey('saveHost');
    final host = vault.entry<HostEntry>('switch')!;
    expect((host.protocol, host.username), (ConnectionProtocol.ssh, 'ops'));
    expect((host.telnet?.port, host.telnet?.username, host.opensWith), (2023, 'admin', ConnectionProtocol.ssh));
  });

  testWidgets('old algorithms are allowed for one host from its editor', (tester) async {
    tester.window(phoneScreen);
    final vault = await tester.vaultWith([sampleHost('switch')]);
    await tester.pumpWidget(localized(HostEditorPage(vault: vault, host: vault.entry<HostEntry>('switch'))));
    await tester.pumpAndSettle();
    await tester.openPart('part-session');
    await tester.ensureVisible(byKey('allowOldAlgorithms'));
    await tester.pumpAndSettle();
    await tester.tapKey('allowOldAlgorithms');
    await tester.tapKey('saveHost');
    expect(vault.entry<HostEntry>('switch')!.allowOldAlgorithms, isTrue);
  });
}
