import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/settings/forwards_at_start.dart';
import 'package:tildeck/ssh/port_forwarding.dart';
import 'package:tildeck/ui/editor_panel.dart';
import 'package:tildeck/ui/identities_page.dart';
import 'package:tildeck/ui/identity_editor.dart';
import 'package:tildeck/ui/key_editor.dart';
import 'package:tildeck/ui/port_forwards_page.dart';
import 'package:tildeck/ui/proxy_editor.dart';
import 'package:tildeck/ui/snippet_editor.dart';
import 'package:tildeck/ui/snippets_page.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';

import 'hosts_support.dart';
import 'test_secrets.dart';
import 'waits.dart';

typedef _Form = ({
  String name,
  Widget Function(PersonalVault vault) page,
  String add,
  Map<String, String> unfinished,
  Map<String, String> rest,
  List<VaultEntry> Function(PersonalVault vault) saved,
  Future<void> Function(BuildContext context, PersonalVault vault, VaultEntry entry) edit,
});

void main() {
  final manager = ForwardManager();
  final forms = <_Form>[
    (
      name: 'snippet',
      page: (vault) => SnippetsPage(vault: vault),
      add: 'addSnippet',
      unfinished: {'snippetCommand': 'df -h'},
      rest: {'snippetName': 'Disk'},
      saved: (vault) => vault.snippets,
      edit: (context, vault, entry) => showEditor(context, snippetEditor(vault, snippet: entry as SnippetEntry).$2),
    ),
    (
      name: 'identity',
      page: (vault) => IdentitiesPage(vault: vault),
      add: 'addIdentity',
      unfinished: {'identityName': 'Deploy'},
      rest: {'identityUsername': 'deploy'},
      saved: (vault) => vault.identities,
      edit: (context, vault, entry) => showEditor(context, identityEditor(vault, entry.id).$2),
    ),
    (
      name: 'forwarding rule',
      page: (vault) => PortForwardsPage(
        vault: vault,
        settings: DeviceSettingsStore(),
        manager: manager,
        connect: (_, _) =>
            ({required attended}) async => throw const ForwardCancelled(),
      ),
      add: 'addForward',
      unfinished: {'forwardName': 'Database', 'forwardBindPort': '5433'},
      rest: {'forwardDestPort': '5432'},
      saved: (vault) => vault.forwards,
      edit: (context, vault, entry) =>
          showForwardEditor(context, vault, DeviceSettingsStore(), rule: entry as PortForwardEntry),
    ),
  ];

  String textIn(WidgetTester tester, String field) => tester
      .widget<EditableText>(find.descendant(of: byKey(field), matching: find.byType(EditableText)))
      .controller
      .text;

  for (final form in forms) {
    Future<(PersonalVault, String)> open(WidgetTester tester, Size size) async {
      tester.window(size);
      final password = testSecret();
      final vault = (await tester.runAsync(() => newVault([sampleHost('web')], password: password)))!;
      await tester.pumpWidget(localized(form.page(vault)));
      await tester.pumpAndSettle();
      await tester.tapKey(form.add);
      return (vault, password);
    }

    testWidgets('on the desktop a ${form.name} is saved as it is typed, beside the list', (tester) async {
      final (vault, _) = await open(tester, desktopWindow);
      expect(byKey('editorPanel'), findsOneWidget);
      for (final MapEntry(key: field, value: text) in {...form.unfinished, ...form.rest}.entries) {
        await tester.type(field, text);
      }
      await tester.pump(const Duration(seconds: 1));
      await tester.saved();
      expect(form.saved(vault), hasLength(1));
      await tester.tapKey('undoChanges');
      expect(form.saved(vault), isEmpty, reason: 'nothing was there before the typing');
    });

    testWidgets('an unfinished ${form.name} is still there after the vault locked, on the phone', (tester) async {
      final (vault, password) = await open(tester, phoneScreen);
      for (final MapEntry(key: field, value: text) in form.unfinished.entries) {
        await tester.type(field, text);
      }
      vault.lock();
      tester.state<NavigatorState>(find.byType(Navigator)).popUntil((route) => route.isFirst);
      await tester.pumpAndSettle();
      await tester.untilUnlocked(vault, password);
      expect(form.saved(vault), isEmpty, reason: 'it cannot be used yet');
      await tester.tapKey(form.add);
      for (final MapEntry(key: field, value: text) in form.unfinished.entries) {
        expect(textIn(tester, field), text);
      }
    });

    testWidgets('a finished ${form.name} is saved when the vault locks, on the phone', (tester) async {
      final (vault, password) = await open(tester, phoneScreen);
      for (final MapEntry(key: field, value: text) in {...form.unfinished, ...form.rest}.entries) {
        await tester.type(field, text);
      }
      vault.lock();
      tester.state<NavigatorState>(find.byType(Navigator)).popUntil((route) => route.isFirst);
      await tester.pumpAndSettle();
      await tester.untilUnlocked(vault, password);
      expect(form.saved(vault), hasLength(1));
    });

    testWidgets('the ${form.name} open on the phone closes when it is deleted elsewhere, and stays deleted', (
      tester,
    ) async {
      final (vault, password) = await open(tester, phoneScreen);
      for (final MapEntry(key: field, value: text) in {...form.unfinished, ...form.rest}.entries) {
        await tester.type(field, text);
      }
      vault.lock();
      tester.state<NavigatorState>(find.byType(Navigator)).popUntil((route) => route.isFirst);
      await tester.pumpAndSettle();
      await tester.untilUnlocked(vault, password);
      for (final question in [false, true]) {
        final entry = form.saved(vault).single;
        form.edit(tester.element(find.byType(Scaffold)), vault, entry).ignore();
        await tester.pumpAndSettle();
        final MapEntry(key: field, value: text) = form.unfinished.entries.last;
        await tester.type(field, '${text}1');
        if (question) {
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        }
        await tester.untilSaved(vault);
        await tester.runAsync(() => vault.delete(entry.id));
        await tester.pump();
        vault.lock();
        await tester.untilUnlocked(vault, password);
        expect(byKey(field), findsNothing);
        if (question) await tester.tapKey('saveDraft');
        expect(form.saved(vault), isEmpty);
        expect(byKey(form.add), findsOneWidget, reason: 'the list is still open');
        await tester.untilDone(() => vault.put(entry), 'the entry to be back');
        await tester.pumpAndSettle();
      }
    });

    testWidgets('leaving a typed ${form.name} on the phone asks first', (tester) async {
      final (vault, _) = await open(tester, phoneScreen);
      final MapEntry(key: field, value: text) = form.unfinished.entries.first;
      await tester.type(field, text);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tapKey('keepEditing');
      expect(textIn(tester, field), text);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tapKey('discardDraft');
      expect(byKey(field), findsNothing);
      expect(form.saved(vault), isEmpty);
    });
  }

  testWidgets('an unfinished draft keeps what another device changed until it is opened again', (tester) async {
    tester.window(desktopWindow);
    const saved = SnippetEntry(id: 's', name: 'Disk', command: 'df');
    final password = testSecret();
    final vault = (await tester.runAsync(() => newVault([saved], password: password)))!;
    await tester.pumpWidget(localized(SnippetsPage(vault: vault)));
    await tester.pumpAndSettle();
    await tester.tapKey('snippet-Disk');
    await tester.type('snippetName', '');
    vault.lock();
    await tester.pumpWidget(localized(const Scaffold()));
    await tester.untilUnlocked(vault, password);
    await tester.runAsync(() => vault.put(saved.copyWith(folder: 'Work')));
    await tester.pumpWidget(localized(SnippetsPage(vault: vault)));
    await tester.pumpAndSettle();
    expect(textIn(tester, 'snippetName'), '', reason: 'the unfinished draft is back');
    await tester.type('snippetName', 'Disk use');
    await tester.tapKey('saveSnippet');
    final now = vault.snippets.single;
    expect((now.name, now.folder), ('Disk use', 'Work'));
  });

  testWidgets('what was unfinished in an entry that is deleted elsewhere is not offered as a new one', (tester) async {
    tester.window(phoneScreen);
    final password = testSecret(), secret = testSecret();
    final saved = IdentityEntry(id: 'i', name: 'Deploy', username: 'deploy', password: secret);
    final vault = (await tester.runAsync(() => newVault([saved], password: password)))!;
    vault.keepUnfinished(IdentityEntry(id: 'i', name: 'Deploy', username: '', password: secret));
    await tester.runAsync(() => vault.delete('i'));
    await tester.pumpWidget(localized(IdentitiesPage(vault: vault)));
    await tester.pumpAndSettle();
    await tester.tapKey('addIdentity');
    expect((textIn(tester, 'identityName'), textIn(tester, 'identityPassword')), ('', ''));
  });

  testWidgets('a proxy that was deleted elsewhere does not come back when its open form is saved', (tester) async {
    tester.window(desktopWindow);
    final proxy = ProxyEntry(id: 'p', name: 'Office', host: 'proxy.test', port: 1080, password: testSecret());
    final vault = await tester.vaultWith([proxy]);
    await tester.pumpWidget(localized(const Scaffold()));
    showProxyEditor(tester.element(find.byType(Scaffold)), vault, proxy: proxy).ignore();
    await tester.pumpAndSettle();
    await tester.type('proxyHost', 'other.test');
    await tester.runAsync(() => vault.delete('p'));
    await tester.tapKey('saveProxy');
    expect(vault.proxies, isEmpty);
    expect(byKey('proxyHost'), findsNothing);
  });

  testWidgets('a password typed beside the list leaves the screen while the vault is locked', (tester) async {
    tester.window(desktopWindow);
    final password = testSecret(), typed = testSecret();
    final vault = (await tester.runAsync(() => newVault([], password: password)))!;
    await tester.pumpWidget(localized(IdentitiesPage(vault: vault)));
    await tester.pumpAndSettle();
    await tester.tapKey('addIdentity');
    await tester.type('identityPassword', typed);
    vault.lock();
    await tester.pumpAndSettle();
    expect(find.byType(EditableText), findsNothing, reason: 'nothing of the vault stays readable in memory');
    await tester.untilUnlocked(vault, password);
    expect(textIn(tester, 'identityPassword') == typed, isTrue);
    expect(vault.identities, isEmpty);
  });

  testWidgets('a copied rule changed beside the list is as it was left after a lock', (tester) async {
    tester.window(desktopWindow);
    final password = testSecret();
    const rule = PortForwardEntry(id: 'r', name: 'Db', hostId: 'web', bindPort: 9000, destHost: 'db', destPort: 1);
    final vault = (await tester.runAsync(() => newVault([sampleHost('web'), rule], password: password)))!;
    await tester.pumpWidget(localized(forms.last.page(vault)));
    await tester.pumpAndSettle();
    await tester.tapKey('forwardMenu-Db');
    await tester.tapKey('duplicateForward');
    await tester.type('forwardName', 'Copy');
    vault.lock();
    await tester.pumpAndSettle();
    await tester.untilUnlocked(vault, password);
    expect(textIn(tester, 'forwardName'), 'Copy');
    await tester.tapKey('saveForward');
    expect(vault.forwards.map((rule) => rule.name), ['Copy', 'Db']);
  });

  group('starting a rule with the app', () {
    const rule = PortForwardEntry(id: 'r', name: 'Db', hostId: 'web', bindPort: 9000, destHost: 'db', destPort: 1);

    Future<(PersonalVault, DeviceSettingsStore, String)> openRules(
      WidgetTester tester, {
      DeviceSettingsStore? store,
    }) async {
      tester.window(desktopWindow);
      final password = testSecret();
      final settings = store ?? DeviceSettingsStore();
      final vault = (await tester.runAsync(() => newVault([sampleHost('web'), rule], password: password)))!;
      await tester.pumpWidget(
        localized(
          PortForwardsPage(
            vault: vault,
            settings: settings,
            manager: manager,
            connect: (_, _) =>
                ({required attended}) async => throw const ForwardCancelled(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return (vault, settings, password);
    }

    bool isOn(WidgetTester tester) => tester.widget<SwitchListTile>(byKey('forwardAutoStart')).value;

    testWidgets('a new rule that is discarded does not come back', (tester) async {
      final (vault, settings, _) = await openRules(tester);
      await tester.tapKey('addForward');
      await tester.tapKey('forwardAutoStart');
      await tester.tapKey('forwardMenu-Db');
      await tester.tapKey('editForward');
      await tester.tapKey('discardDraft');
      expect(textIn(tester, 'forwardName'), 'Db');
      expect(vault.unfinished<PortForwardEntry>(), isEmpty);
      expect(settings.value.startsHere(rule), isFalse);
    });

    testWidgets('is undone with the rest', (tester) async {
      final (_, settings, _) = await openRules(tester);
      await tester.tapKey('forwardMenu-Db');
      await tester.tapKey('editForward');
      await tester.tapKey('forwardAutoStart');
      await tester.pump(const Duration(seconds: 1));
      await tester.saved();
      expect(settings.value.startsHere(rule), isTrue);
      await tester.tapKey('undoChanges');
      expect((isOn(tester), settings.value.startsHere(rule)), (false, false));
      expect(byKey('undoChanges'), findsNothing);
    });

    for (final onlyVault in [false, true]) {
      final what = onlyVault ? 'the vault' : 'the settings of this device';
      testWidgets('is as before once a save that failed for $what is discarded', (tester) async {
        final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('tildeck-settings')))!;
        addTearDown(() => dir.delete(recursive: true));
        final file = File('${dir.path}/settings.json');
        var full = !onlyVault;
        final store = DeviceSettingsStore(
          resolveFile: () async => full ? throw const FileSystemException('disk full') : file,
        );
        final (vault, settings, _) = await openRules(tester, store: store);
        final inTheWay = onlyVault
            ? await tester.runAsync(() async => Directory('${(await vault.resolveFile()).path}.$pid.tmp').create())
            : null;
        await tester.tapKey('forwardMenu-Db');
        await tester.tapKey('editForward');
        await tester.type('forwardName', 'Database');
        await tester.tapKey('forwardAutoStart');
        await tester.pump(const Duration(seconds: 1));
        await tester.until(() => byKey('saveFailure').evaluate().isNotEmpty, 'the failure to be shown');
        await tester.tapKey('closePanel');
        await tester.until(() => byKey('discardDraft').evaluate().isNotEmpty, 'the question');
        await tester.pumpAndSettle();
        await tester.tapKey('discardDraft');
        await tester.until(() => byKey('forwardName').evaluate().isEmpty, 'the panel to close');

        full = false;
        await tester.runAsync(() async => inTheWay?.delete());
        await tester.untilDone(
          () => settings.update(settings.value.copyWith(filesOnePane: true)),
          'another setting to be saved',
        );
        final next = DeviceSettingsStore(resolveFile: () async => file);
        await tester.runAsync(next.load);
        expect((next.value.filesOnePane, next.value.startsHere(rule)), (true, false));
        expect(vault.entry<PortForwardEntry>('r')!.name, 'Db');
      });
    }

    testWidgets('stays chosen in an unfinished rule after a lock', (tester) async {
      final (vault, _, password) = await openRules(tester);
      await tester.tapKey('addForward');
      await tester.type('forwardName', 'Web');
      await tester.tapKey('forwardAutoStart');
      vault.lock();
      await tester.pumpAndSettle();
      await tester.untilUnlocked(vault, password);
      expect((textIn(tester, 'forwardName'), isOn(tester)), ('Web', true));
    });
  });

  testWidgets('a key that is still being made can be left without a question', (tester) async {
    tester.window(desktopWindow);
    final vault = await tester.vaultWith([]);
    await tester.pumpWidget(localized(const Scaffold()));
    showKeyGenerator(tester.element(find.byType(Scaffold)), vault).ignore();
    await tester.pumpAndSettle();
    await tester.type('keyName', 'Laptop');
    await tester.tap(find.text('ECDSA'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('generate'));
    await tester.pump();
    await tester.tapAt(const Offset(5, 5));
    await tester.pump(const Duration(seconds: 1));
    await tester.until(() => vault.keys.isNotEmpty, 'the key');
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('choosing another kind of proxy counts as a change when the form closes', (tester) async {
    tester.window(desktopWindow);
    const proxy = ProxyEntry(id: 'p', name: 'Office', host: 'proxy.test', port: 1080);
    final vault = await tester.vaultWith([proxy]);
    await tester.pumpWidget(localized(const Scaffold()));
    showProxyEditor(tester.element(find.byType(Scaffold)), vault, proxy: proxy).ignore();
    await tester.pumpAndSettle();
    await tester.tap(find.text('HTTP'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(byKey('keepEditing'), findsOneWidget);
  });

  for (final (name, field, open) in <(String, String, Future<Object?> Function(BuildContext, PersonalVault))>[
    ('an imported key', 'keyPem', showKeyEditor),
    ('a new key', 'newKeyPassphrase', showKeyGenerator),
    ('a proxy', 'proxyPassword', showProxyEditor),
  ]) {
    testWidgets('a tap outside $name asks before it drops what was typed', (tester) async {
      tester.window(desktopWindow);
      final vault = await tester.vaultWith([]);
      await tester.pumpWidget(localized(const Scaffold()));
      open(tester.element(find.byType(Scaffold)), vault).ignore();
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(byKey(field), findsNothing, reason: 'nothing was typed');

      open(tester.element(find.byType(Scaffold)), vault).ignore();
      await tester.pumpAndSettle();
      final typed = testSecret();
      await tester.type(field, typed);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      await tester.tapKey('keepEditing');
      expect(textIn(tester, field) == typed, isTrue);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.tapKey('discardDraft');
      expect(byKey(field), findsNothing);
      expect([...vault.keys, ...vault.proxies], isEmpty);
    });
  }
}
