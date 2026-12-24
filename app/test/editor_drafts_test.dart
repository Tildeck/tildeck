import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/port_forwarding.dart';
import 'package:tildeck/ui/identities_page.dart';
import 'package:tildeck/ui/key_editor.dart';
import 'package:tildeck/ui/port_forwards_page.dart';
import 'package:tildeck/ui/proxy_editor.dart';
import 'package:tildeck/ui/snippets_page.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';

import 'hosts_support.dart';
import 'test_secrets.dart';

typedef _Form = ({
  String name,
  Widget Function(Vault vault) page,
  String add,
  Map<String, String> unfinished,
  Map<String, String> rest,
  List<VaultEntry> Function(Vault vault) saved,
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
    ),
    (
      name: 'identity',
      page: (vault) => IdentitiesPage(vault: vault),
      add: 'addIdentity',
      unfinished: {'identityName': 'Deploy'},
      rest: {'identityUsername': 'deploy'},
      saved: (vault) => vault.identities,
    ),
    (
      name: 'forwarding rule',
      page: (vault) => PortForwardsPage(
        vault: vault,
        manager: manager,
        connect: (_, _) =>
            ({required attended}) async => throw const ForwardCancelled(),
      ),
      add: 'addForward',
      unfinished: {'forwardName': 'Database', 'forwardBindPort': '5433'},
      rest: {'forwardDestPort': '5432'},
      saved: (vault) => vault.forwards,
    ),
  ];

  String textIn(WidgetTester tester, String field) => tester
      .widget<EditableText>(find.descendant(of: byKey(field), matching: find.byType(EditableText)))
      .controller
      .text;

  for (final form in forms) {
    Future<(Vault, String)> open(WidgetTester tester, Size size) async {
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

  for (final (name, field, open) in <(String, String, Future<Object?> Function(BuildContext, Vault))>[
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
