import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/host_os.dart';
import 'package:tildeck/ssh/serial_settings.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ui/group_editor_page.dart';
import 'package:tildeck/ui/host_editor_page.dart';
import 'package:tildeck/vault/host_settings.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/take_back.dart';
import 'package:tildeck/vault/vault.dart';

import 'hosts_support.dart';
import 'test_secrets.dart';
import 'waits.dart';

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

  Future<void> editElsewhere(WidgetTester tester, PersonalVault vault, String id, Map<String, Object?> change) async {
    final entry = vault.entry<VaultEntry>(id)!;
    await tester.runAsync(() => vault.put(VaultEntry.fromJson(id, entry.type, {...entry.dataJson(), ...change})));
    await tester.pumpAndSettle();
  }

  testWidgets('undo takes back only what was typed here, not what another device changed meanwhile', (tester) async {
    final vault = await tester.vaultWith([sampleHost('web')]);
    await tester.showHosts(vault);
    await openEditor(tester, 'web');
    await editElsewhere(tester, vault, 'web', {'notes': 'rack 4', 'username': 'root'});
    await tester.type('hostName', 'Front end');
    await tester.type('host', 'front.example.com');
    await tester.type('username', 'deploy');
    await tester.pump(pause);
    await tester.saved();
    await editElsewhere(tester, vault, 'web', {'port': 2200, 'own_port': true, 'host': 'new.example.com'});
    await tester.tapKey('undoChanges');
    final web = vault.entry<HostEntry>('web')!;
    expect(web.name, 'web');
    expect((web.notes, web.port), ('rack 4', 2200));
    expect(web.username, 'root', reason: 'the value it replaced, not the older one of the open form');
    expect(web.host, 'new.example.com', reason: 'changed elsewhere after it was saved here');
    expect(tester.widget<TextFormField>(byKey('hostName')).controller!.text, 'web');
    expect(tester.widget<TextFormField>(byKey('username')).controller!.text, 'root');
    await tester.tapKey('saveHost');
    expect(vault.entry<HostEntry>('web')!.dataJson(), web.dataJson());
  });

  testWidgets('a host open on the phone closes when it is deleted elsewhere, also under the form of a new key', (
    tester,
  ) async {
    final vault = await tester.vaultWith([sampleHost('web'), sampleHost('db')]);
    await tester.showHosts(vault, desktop: false);
    for (final (id, withNewKey) in [('web', false), ('db', true)]) {
      await openEditor(tester, id);
      await tester.type('hostName', 'Front end');
      if (withNewKey) {
        await tester.ensureVisible(byKey('hostAddKey'));
        await tester.pumpAndSettle();
        await tester.tapKey('hostAddKey');
        await tester.tapKey('hostGenerateKey');
      }
      await tester.runAsync(() => vault.delete(id));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('hostName'), skipOffstage: false), findsNothing);
      if (withNewKey) await tester.tap(find.text('Cancel'));
      await tester.saved();
      expect(vault.entry<HostEntry>(id), isNull);
      expect(byKey('addHost'), findsOneWidget);
    }
  });

  testWidgets('a new host on the phone that could not be saved is discarded and leaves the list open', (tester) async {
    final vault = await tester.vaultWith([]);
    await tester.showHosts(vault, desktop: false);
    await tester.tapKey('addHost');
    await tester.type('host', 'web.example.com');
    final full = (await tester.runAsync(
      () async => Directory('${(await vault.resolveFile()).path}.$pid.tmp').create(),
    ))!;
    await tester.tap(byKey('saveHost'));
    await tester.until(() => byKey('saveFailure').evaluate().isNotEmpty, 'the failure');
    await tester.runAsync(full.delete);
    await goBack(tester);
    await tester.tapKey('discardDraft');
    expect(vault.hosts, isEmpty);
    expect(byKey('host'), findsNothing);
    expect(byKey('addHost'), findsOneWidget);
  });

  testWidgets('undo in the group editor keeps what another device changed meanwhile', (tester) async {
    final vault = await tester.vaultWith([
      sampleHost('web', group: 'Office'),
      const GroupEntry(id: 'g', name: 'Office', username: 'office'),
    ]);
    tester.window(desktopWindow);
    await tester.pumpWidget(localized(GroupEditorPage(vault: vault, name: 'Office', onDone: () {})));
    await tester.pumpAndSettle();
    await tester.type('groupUsername', 'deploy');
    await tester.pump(pause);
    await tester.saved();
    await editElsewhere(tester, vault, 'g', {'port': 2200});
    await tester.tapKey('undoChanges');
    final group = vault.entry<GroupEntry>('g')!;
    expect((group.username, group.port), ('office', 2200));
  });

  Future<Directory> fillDisk(WidgetTester tester, PersonalVault vault) async =>
      (await tester.runAsync(() async => Directory('${(await vault.resolveFile()).path}.$pid.tmp').create()))!;

  Future<void> openNewHostPanel(WidgetTester tester, PersonalVault vault) async {
    await tester.showHosts(vault);
    await tester.tapKey('addHost');
  }

  Future<void> openNewHostDialog(WidgetTester tester, PersonalVault vault) async {
    tester.window(desktopWindow);
    await tester.pumpWidget(localized(const Scaffold()));
    showNewHostEditor(tester.element(find.byType(Scaffold)), vault).ignore();
    await tester.pumpAndSettle();
  }

  Future<void> openGroupPanel(WidgetTester tester, PersonalVault vault) async {
    await tester.showHosts(vault);
    await tester.tapKey('groupSettings-Office');
  }

  Future<void> openHostPanel(WidgetTester tester, PersonalVault vault) async {
    await tester.showHosts(vault);
    await openEditor(tester, 'web');
  }

  Future<void> openHostDialog(WidgetTester tester, PersonalVault vault) async {
    tester.window(desktopWindow);
    await tester.pumpWidget(localized(const Scaffold()));
    showHostEditor(tester.element(find.byType(Scaffold)), vault, vault.entry<HostEntry>('web')!).ignore();
    await tester.pumpAndSettle();
  }

  for (final (where, open) in [('side panel', openNewHostPanel), ('dialog', openNewHostDialog)]) {
    testWidgets('undo of a new host in the $where deletes it, unless something else changed it', (tester) async {
      final vault = await tester.vaultWith([]);
      Future<void> addHost() async {
        await open(tester, vault);
        await tester.type('host', 'front.example.com');
        await tester.pump(pause);
        await tester.saved();
        await tester.type('hostName', 'Front end');
        await tester.pump(pause);
        await tester.saved();
      }

      await addHost();
      expect(vault.hosts, hasLength(1));
      await tester.tapKey('undoChanges');
      expect(vault.hosts, isEmpty);

      await addHost();
      final id = vault.hosts.single.id;
      await editElsewhere(tester, vault, id, {'notes': 'rack 4', 'port': 2200, 'own_port': true});
      await tester.type('port', '2222');
      await tester.pump(pause);
      await tester.saved();
      await tester.tapKey('undoChanges');
      final kept = vault.entry<HostEntry>(id)!;
      expect((kept.host, kept.notes), ('front.example.com', 'rack 4'));
      expect(kept.port, 2200, reason: 'the value that was replaced here');

      await tester.type('port', '2222');
      await tester.pump(pause);
      await tester.saved();
      await tester.tapKey('undoChanges');
      expect(vault.entry<HostEntry>(id)?.notes, 'rack 4', reason: 'a second undo does not take it for its own either');
    });
  }

  testWidgets('undo of a new host keeps it when a newer version of the app added something to it', (tester) async {
    final vault = await tester.vaultWith([]);
    await openNewHostPanel(tester, vault);
    await tester.type('host', 'front.example.com');
    await tester.pump(pause);
    await tester.saved();
    await editElsewhere(tester, vault, vault.hosts.single.id, {'wake_on_lan': true});
    expect(byKey('undoChanges'), findsNothing, reason: 'nothing here can be taken back');
    await tester.tapKey('saveHost');
    expect(vault.hosts.single.newerFields, {'wake_on_lan': true});
  });

  testWidgets('undo of the first settings of a group deletes them, unless something else changed them', (tester) async {
    final vault = await tester.vaultWith([sampleHost('web', group: 'Office')]);
    Future<void> giveUsername() async {
      await openGroupPanel(tester, vault);
      await tester.type('groupUsername', 'deploy');
      await tester.pump(pause);
      await tester.saved();
    }

    await giveUsername();
    await tester.tapKey('undoChanges');
    expect(vault.groups, isEmpty);
    await giveUsername();
    await editElsewhere(tester, vault, vault.groups.single.id, {'port': 2200});
    expect(byKey('undoChanges'), findsNothing, reason: 'nothing here can be taken back');
    await tester.tapKey('saveGroup');
    expect((vault.groups.single.name, vault.groups.single.port), ('Office', 2200));
  });

  testWidgets('undo of the first settings of a group is not offered once a cloud account fills it', (tester) async {
    final vault = await tester.vaultWith([sampleHost('web', group: 'Office')]);
    await openGroupPanel(tester, vault);
    await tester.type('groupUsername', 'deploy');
    await tester.pump(pause);
    await tester.saved();
    expect(byKey('undoChanges'), findsOneWidget);
    final link = CloudLinkEntry(
      id: 'link',
      provider: CloudProvider.hetzner,
      groupId: vault.groups.single.id,
      hostIdSeed: 'seed',
      credentials: {'token': testSecret()},
    );
    await tester.runAsync(() => vault.put(link));
    await tester.pumpAndSettle();
    expect(byKey('undoChanges'), findsNothing);
  });

  for (final (what, usedBy) in [
    ('a workspace', (String id) => WorkspaceEntry(id: 'w', name: 'Morning', hostIds: [id])),
    ('a snippet', (String id) => SnippetEntry(id: 's', name: 'Uptime', command: 'uptime', targets: [id])),
  ]) {
    testWidgets('undo of a new host is not offered once $what uses it', (tester) async {
      final vault = await tester.vaultWith([]);
      await openNewHostPanel(tester, vault);
      await tester.type('host', 'front.example.com');
      await tester.pump(pause);
      await tester.saved();
      expect(byKey('undoChanges'), findsOneWidget);
      await tester.runAsync(() => vault.put(usedBy(vault.hosts.single.id)));
      await tester.pumpAndSettle();
      expect(byKey('undoChanges'), findsNothing);
      await tester.tapKey('saveHost');
      expect(vault.hosts, hasLength(1));
    });
  }

  testWidgets('undo deletes a new host also after its first connection told which system it runs', (tester) async {
    final vault = await tester.vaultWith([]);
    await openNewHostPanel(tester, vault);
    await tester.type('host', 'front.example.com');
    await tester.pump(pause);
    await tester.saved();
    final host = vault.hosts.single;
    final detected = HostEntry.fromJson(host.id, {...host.dataJson(), 'os': HostOs.ubuntu.name});
    await tester.runAsync(() => vault.putAll(const [], refreshed: [detected]));
    await tester.pumpAndSettle();
    expect(vault.hosts.single.os, HostOs.ubuntu);
    await tester.tapKey('undoChanges');
    expect(vault.hosts, isEmpty);
  });

  testWidgets('discarding a new host that did not reach the disk keeps what another device added to it', (
    tester,
  ) async {
    final vault = await tester.vaultWith([]);
    await openNewHostPanel(tester, vault);
    final full = await fillDisk(tester, vault);
    await tester.type('host', 'front.example.com');
    await tester.pump(pause);
    await tester.saved();
    await tester.runAsync(full.delete);
    final host = vault.hosts.single;
    await tester.runAsync(() => vault.put(HostEntry.fromJson(host.id, {...host.dataJson(), 'notes': 'rack 4'})));
    await tester.pumpAndSettle();
    await tester.type('port', 'x');
    await tester.tapKey('closePanel');
    await tester.tapKey('discardDraft');
    expect(vault.hosts.single.notes, 'rack 4');
  });

  for (final (where, open, field) in [
    ('host panel', openHostPanel, 'hostName'),
    ('host dialog', openHostDialog, 'hostName'),
    ('group panel', openGroupPanel, 'groupUsername'),
  ]) {
    testWidgets('the $where says Saved only while everything typed is on the disk', (tester) async {
      final vault = await tester.vaultWith([sampleHost('web', group: 'Office')]);
      await open(tester, vault);
      expect(find.text('Saved'), findsNothing);
      await tester.type(field, 'first');
      expect(find.text('Saved'), findsNothing);
      await tester.pump(pause);
      await tester.saved();
      expect(find.text('Saved'), findsOneWidget);

      await tester.type(field, 'second');
      expect(find.text('Saved'), findsNothing, reason: 'typed, and not saved yet');
      await tester.pump(pause);
      expect(find.text('Saved'), findsNothing, reason: 'still being written');
      await tester.saved();
      expect(find.text('Saved'), findsOneWidget);
    });
  }

  for (final (where, open, name, environment, part, save) in [
    ('host panel', openHostPanel, 'hostName', 'hostEnv', 'part-session', 'saveHost'),
    ('host dialog', openHostDialog, 'hostName', 'hostEnv', 'part-session', 'saveHost'),
    ('group panel', openGroupPanel, 'groupUsername', 'groupEnv', null, 'saveGroup'),
  ]) {
    testWidgets('an unfinished environment variable in the $where is not Saved, and closing asks about it', (
      tester,
    ) async {
      final vault = await tester.vaultWith([sampleHost('web', group: 'Office')]);
      await open(tester, vault);
      await tester.type(name, 'first');
      await tester.pump(pause);
      await tester.saved();
      expect(find.text('Saved'), findsOneWidget);
      if (part != null) await tester.openPart(part);
      await tester.type(environment, 'LANG');
      await tester.pump(pause);
      await tester.saved();
      expect(find.text('Saved'), findsNothing);
      await tester.tapKey('closePanel');
      expect(byKey('discardDraft'), findsOneWidget);
      await tester.tapKey('keepEditing');
      await tester.type(environment, 'LANG=C');
      await tester.tapKey(save);
      final env = part == null ? vault.groups.single.env : vault.entry<HostEntry>('web')!.env;
      expect(env, {'LANG': 'C'});
    });
  }

  Future<HostEntry> onDisk(WidgetTester tester, PersonalVault vault, String password) async =>
      (await tester.runAsync(() async {
        vault.lock();
        await vault.load();
        await vault.unlock(password);
        return vault.entry<HostEntry>('web')!;
      }))!;

  testWidgets('an edit that did not reach the disk says so, stays in the form, and is saved again', (tester) async {
    final password = testSecret();
    final vault = (await tester.runAsync(() => newVault([sampleHost('web')], password: password)))!;
    await tester.showHosts(vault);
    final full = await fillDisk(tester, vault);
    await openEditor(tester, 'web');
    await tester.type('hostName', 'Front end');
    await tester.pump(pause);
    await tester.saved();
    expect(find.text('Saved'), findsNothing);
    expect(find.textContaining('Check that there is free space'), findsOneWidget);
    await tester.tapKey('saveHost');
    expect(byKey('hostName'), findsOneWidget, reason: 'done, but not saved');
    await tester.tapKey('closePanel');
    expect(byKey('discardDraft'), findsOneWidget);
    await tester.tapKey('keepEditing');

    await tester.runAsync(full.delete);
    await tester.tapKey('saveHost');
    expect(byKey('hostName'), findsNothing);
    expect((await onDisk(tester, vault, password)).name, 'Front end');
  });

  testWidgets('what is typed while a save is under way is still unsaved after it', (tester) async {
    final vault = await tester.vaultWith([sampleHost('web')]);
    await tester.showHosts(vault);
    await openEditor(tester, 'web');
    await tester.type('hostName', 'Front');
    await tester.pump(pause);
    await tester.enterText(byKey('hostName'), 'Front end');
    await tester.untilSaved(vault);
    await tester.pump(pause);
    await tester.saved();
    expect(vault.entry<HostEntry>('web')!.name, 'Front end');
    await tester.tapKey('undoChanges');
    expect(vault.entry<HostEntry>('web')!.name, 'web');
  });

  testWidgets('on the phone a save that failed keeps the form open, and discarding it changes nothing', (tester) async {
    final password = testSecret();
    final vault = (await tester.runAsync(() => newVault([sampleHost('web')], password: password)))!;
    await tester.showHosts(vault, desktop: false);
    final full = await fillDisk(tester, vault);
    await openEditor(tester, 'web');
    await tester.type('hostName', 'Front end');
    await tester.tapKey('saveHost');
    await tester.tapKey('saveHost');
    expect(byKey('hostName'), findsOneWidget);
    expect(find.textContaining('Check that there is free space'), findsOneWidget);
    await goBack(tester);
    await tester.tapKey('discardDraft');
    expect((byKey('hostName').evaluate().isEmpty, vault.entry<HostEntry>('web')!.name), (true, 'web'));
    await tester.runAsync(full.delete);
    await tester.saved();
    expect((await onDisk(tester, vault, password)).name, 'web');
  });

  for (final desktop in [true, false]) {
    final where = desktop ? 'desktop' : 'phone';
    testWidgets('on the $where a value typed back after a failed save is what reaches the disk', (tester) async {
      final password = testSecret();
      final vault = (await tester.runAsync(() => newVault([sampleHost('web')], password: password)))!;
      await tester.showHosts(vault, desktop: desktop);
      final full = await fillDisk(tester, vault);
      await openEditor(tester, 'web');
      await tester.type('host', 'wrong.example.com');
      if (!desktop) await tester.tapKey('saveHost');
      await tester.pump(pause);
      await tester.saved();
      expect(byKey('saveFailure'), findsOneWidget);
      await tester.type('host', 'web.example.com');
      await tester.runAsync(full.delete);
      await tester.tapKey('saveHost');
      expect(byKey('host'), findsNothing);
      expect(vault.entry<HostEntry>('web')!.host, 'web.example.com');
      expect((await onDisk(tester, vault, password)).host, 'web.example.com');
    });
  }

  testWidgets('leaving after a value was typed back on a full disk leaves nothing of the failed save', (tester) async {
    final password = testSecret();
    final vault = (await tester.runAsync(() => newVault([sampleHost('web')], password: password)))!;
    await tester.showHosts(vault);
    final full = await fillDisk(tester, vault);
    await openEditor(tester, 'web');
    await tester.type('host', 'wrong.example.com');
    await tester.pump(pause);
    await tester.saved();
    await tester.type('host', 'web.example.com');
    await tester.tapKey('closePanel');
    await tester.tapKey('discardDraft');
    expect((byKey('host').evaluate().isEmpty, vault.entry<HostEntry>('web')!.host), (true, 'web.example.com'));
    await tester.runAsync(full.delete);
    await tester.saved();
    expect((await onDisk(tester, vault, password)).host, 'web.example.com');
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

  testWidgets('an unfinished host keeps what another device changed until it is opened again', (tester) async {
    final vault = await tester.vaultWith([sampleHost('web')]);
    await tester.showHosts(vault);
    await openEditor(tester, 'web');
    await tester.type('port', 'none');
    await tester.openPart('part-session');
    await tester.type('hostEnv', 'half');
    await tester.pumpWidget(const SizedBox());
    await editElsewhere(tester, vault, 'web', {'notes': 'rack 4', 'username': 'root'});
    await tester.showHosts(vault);
    await tester.openPart('part-session');
    String shown(String key) => tester.widget<TextFormField>(byKey(key)).controller!.text;
    expect((shown('port'), shown('hostEnv')), ('none', 'half'), reason: 'the unfinished draft is back');
    await tester.type('port', '2200');
    await tester.type('hostEnv', 'A=1');
    await tester.tapKey('saveHost');
    final now = vault.entry<HostEntry>('web')!;
    expect((now.port, now.env['A'], now.notes, now.username), (2200, '1', 'rack 4', 'root'));
  });

  testWidgets('what was unfinished in a host that is deleted elsewhere is not offered as a new one', (tester) async {
    final vault = await tester.vaultWith([sampleHost('web')]);
    await tester.showHosts(vault);
    await openEditor(tester, 'web');
    await tester.type('port', 'none');
    await tester.pumpWidget(const SizedBox());
    expect(unfinishedHost(vault), isNotNull);
    await tester.runAsync(() => vault.delete('web'));
    await tester.showHosts(vault);
    expect(byKey('host'), findsNothing);
    await tester.tapKey('addHost');
    String shown(String key) => tester.widget<TextFormField>(byKey(key)).controller!.text;
    expect([shown('host'), shown('port'), shown('password')], everyElement(isEmpty));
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

  testWidgets('the route names an agent only while there is no jump host', (tester) async {
    tester.window(phoneScreen);
    final vault = await tester.vaultWith([
      const RelayEntry(id: 'office', name: 'Office', agentId: 'agent-office'),
      sampleHost('jump'),
      const GroupEntry(id: 'g', name: 'Site', jumpHostId: 'jump'),
      HostEntry.fromJson('web', {...sampleHost('web', group: 'Site').dataJson(), 'proxy_id': 'office'}),
    ]);
    await tester.pumpWidget(localized(HostEditorPage(vault: vault, host: vault.entry<HostEntry>('web'))));
    await tester.pumpAndSettle();
    expect(find.text('Through jump'), findsOneWidget);
    await tester.choose('jumpHost', 'Directly');
    expect(find.text('Directly · Office (relay agent)'), findsOneWidget);
    await tester.tapKey('saveHost');
    expect(vault.entry<HostEntry>('web')!.proxyId, 'office');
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

  testWidgets('the editor shows what the group gives, and a host can differ from it and go back', (tester) async {
    tester.window(const Size(1000, 3200));
    final vault = await tester.vaultWith([
      sampleHost('switch', group: 'Lab'),
      const GroupEntry(
        id: 'g',
        name: 'Lab',
        mosh: true,
        allowOldAlgorithms: true,
        terminalType: 'vt100',
        charset: TerminalCharset.cp437,
        backspaceIsCtrlH: true,
        telnetPort: 2023,
      ),
    ]);
    HostEntry host() => vault.entry<HostEntry>('switch')!;
    await tester.pumpWidget(localized(HostEditorPage(vault: vault, host: host())));
    await tester.pumpAndSettle();
    expect(find.text('SSH, Mosh'), findsOneWidget);
    await tester.openPart('part-protocol');
    await tester.openPart('part-session');
    bool on(String key) => tester.widget<SwitchListTile>(byKey(key)).value;
    expect(
      [on('mosh'), on('allowOldAlgorithms'), on('backspaceIsCtrlH'), on('agentForwarding')],
      [true, true, true, false],
    );
    expect(find.textContaining('As in the group Lab.'), findsNWidgets(3));
    expect(find.text('vt100 (from Lab)'), findsOneWidget);
    expect(find.textContaining('(from Lab)'), findsNWidgets(2));
    await tester.tapKey('mosh');
    await tester.tapKey('allowOldAlgorithms');
    await tester.choose('charset', 'UTF-8');
    expect(find.textContaining('As in the group Lab.'), findsOneWidget);
    await tester.tapKey('allowOldAlgorithms');
    await tester.tapKey('alsoTelnet');
    await tester.tapKey('saveHost');
    expect((host().mosh, host().allowOldAlgorithms, host().charset), (false, null, TerminalCharset.utf8));
    expect(portOf(vault, host().overTelnet), 2023);
  });

  testWidgets('a setting changed here leaves what another device chose for another setting of the group', (
    tester,
  ) async {
    tester.window(const Size(1000, 3200));
    const web = HostEntry(id: 'web', name: 'web', host: 'web.example.com', username: 'ops', group: 'Lab');
    const refusing = HostEntry(
      id: 'web',
      name: 'web',
      host: 'web.example.com',
      username: 'ops',
      group: 'Lab',
      agentForwarding: false,
      mosh: true,
    );
    final vault = await tester.vaultWith([
      web,
      const GroupEntry(id: 'g', name: 'Lab', agentForwarding: true, backspaceIsCtrlH: true, mosh: true),
    ]);
    await tester.pumpWidget(localized(HostEditorPage(vault: vault, host: web)));
    await tester.pumpAndSettle();
    await tester.openPart('part-protocol');
    await tester.openPart('part-session');
    await tester.runAsync(() => vault.put(refusing));
    await tester.pumpAndSettle();
    await tester.tapKey('backspaceIsCtrlH');
    await tester.tapKey('mosh');
    await tester.tapKey('saveHost');
    final host = vault.entry<HostEntry>('web')!;
    expect((host.agentForwarding, host.backspaceIsCtrlH), (false, false));
    expect(host.mosh, isFalse, reason: 'the last choice for one setting is the one saved here');
  });

  testWidgets('variables and tags added here join those another device added, and undo leaves those', (tester) async {
    HostEntry web(Map<String, String> env, List<String> tags) =>
        HostEntry(id: 'web', name: 'web', host: 'web.example.com', username: 'ops', env: env, tags: tags);
    final vault = await tester.vaultWith([
      web({'A': '1', 'OLD': '1'}, ['prod']),
    ]);
    Map<String, String> env() => vault.entry<HostEntry>('web')!.env;
    await tester.showHosts(vault);
    await openEditor(tester, 'web');
    await tester.openPart('part-session');
    await tester.runAsync(() => vault.put(web({'A': '2', 'OLD': '1', 'C': '3'}, ['prod', 'db'])));
    await tester.type('hostEnv', 'A=1\nB=2');
    await tester.pump(pause);
    await tester.saved();
    expect(env(), {'A': '2', 'C': '3', 'B': '2'});
    await tester.type('hostEnv', 'A=1\nB=22');
    await tester.pump(pause);
    await tester.saved();
    expect(env(), {'A': '2', 'C': '3', 'B': '22'});
    expect(vault.entry<HostEntry>('web')!.tags, ['prod', 'db']);
    await tester.tapKey('undoChanges');
    expect(env(), {'A': '2', 'OLD': '1', 'C': '3'});
  });

  test('an edit joins what changed meanwhile part by part, and an ordered choice is replaced whole', () async {
    final telnetPassword = testSecret();
    HostEntry switchWith({
      List<String> tags = const [],
      List<String> jumps = const [],
      TelnetAccess? telnet,
      SerialSettings serial = SerialSettings.usual,
    }) => HostEntry(
      id: 'switch',
      name: 'switch',
      host: 'switch',
      username: '',
      tags: tags,
      jumpHostId: jumps.lastOrNull,
      earlierJumpHostIds: jumps.isEmpty ? const [] : jumps.sublist(0, jumps.length - 1),
      telnet: telnet,
      serial: serial,
    );
    const evenParity = SerialSettings(parity: SerialParity.even);
    final opened = switchWith(
      tags: ['lab', 'old'],
      jumps: ['a', 'b', 'c'],
      telnet: const TelnetAccess(),
      serial: evenParity,
    );
    final vault = await newVault([
      switchWith(
        tags: ['lab', 'old', 'core'],
        jumps: ['x', 'a', 'b', 'c'],
        telnet: TelnetAccess(password: telnetPassword),
        serial: evenParity,
      ),
    ]);
    final edited = switchWith(
      tags: ['mine', 'lab'],
      jumps: ['b', 'a', 'c'],
      telnet: const TelnetAccess(port: 2023, ownPort: true),
    );
    final joined = onLatest(vault, edited, opened: opened);
    expect(joined.tags, ['lab', 'core', 'mine']);
    expect(joined.jumpHostIds, ['b', 'a', 'c']);
    expect((joined.telnet!.port, joined.telnet!.password == telnetPassword), (2023, true));
    expect(joined.serial, SerialSettings.usual);
    expect(onLatest(vault, switchWith(), opened: opened).telnet, isNull);
  });

  testWidgets('a group sets how its hosts connect, over SSH and over Telnet', (tester) async {
    tester.window(const Size(1000, 3200));
    final vault = await tester.vaultWith([]);
    await tester.pumpWidget(localized(GroupEditorPage(vault: vault, name: 'Lab')));
    await tester.pumpAndSettle();
    for (final key in ['mosh', 'agentForwarding', 'allowOldAlgorithms', 'backspaceIsCtrlH']) {
      await tester.tapKey(key);
    }
    await tester.tapKey('backspaceIsCtrlH');
    await tester.type('telnetUsername', 'admin');
    await tester.type('telnetPort', '99999');
    final password = testSecret();
    await tester.type('telnetPassword', password);
    await tester.choose('terminalType', 'vt100');
    await tester.tapKey('saveGroup');
    expect(vault.groups, isEmpty, reason: 'the port is not a port');
    await tester.type('telnetPort', '2023');
    await tester.tapKey('saveGroup');
    final group = vault.groups.single;
    expect((group.mosh, group.agentForwarding, group.allowOldAlgorithms), (true, true, true));
    expect((group.backspaceIsCtrlH, group.moshCommand, group.charset), (null, null, null));
    expect((group.telnetUsername, group.telnetPort, group.terminalType), ('admin', 2023, 'vt100'));
    expect(group.telnetPassword == password, isTrue);
  });

  testWidgets('a Telnet host has a startup snippet, and none of the choices of SSH', (tester) async {
    tester.window(phoneScreen);
    final vault = await tester.vaultWith([
      const SnippetEntry(id: 's1', name: 'Hello', command: 'echo hi'),
      const HostEntry(
        id: 'switch',
        name: 'switch',
        host: 'switch.example.com',
        username: '',
        protocol: ConnectionProtocol.telnet,
      ),
    ]);
    await tester.pumpWidget(localized(HostEditorPage(vault: vault, host: vault.entry<HostEntry>('switch'))));
    await tester.pumpAndSettle();
    await tester.openPart('part-session');
    await tester.choose('startupSnippet', 'Hello');
    expect(byKey('hostEnv'), findsNothing);
    await tester.tapKey('saveHost');
    expect(vault.entry<HostEntry>('switch')!.startupSnippetId, 's1');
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
