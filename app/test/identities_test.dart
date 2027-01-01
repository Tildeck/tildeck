import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/hosts_page.dart';
import 'package:tildeck/ui/identities_page.dart';
import 'package:tildeck/ui/save_after_connecting.dart';
import 'package:tildeck/ui/sign_in_form.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'test_secrets.dart';

Widget app(Widget home) => MaterialApp(
  theme: buildTheme(Brightness.light),
  locale: const Locale('en'),
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: const [
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  home: home,
);

void main() {
  final deployKey = testSecret();
  final adminPassword = testSecret();
  final newAdminPassword = testSecret();
  final ownPassword = testSecret();
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('tildeck-identities'));
  tearDown(() => dir.delete(recursive: true));

  Future<PersonalVault> openVault(WidgetTester tester) async => (await tester.runAsync(() async {
    final v = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
    await v.load();
    await v.create(testSecret());
    await v.put(KeyEntry(id: 'k1', name: 'Deploy key', privateKey: deployKey));
    await v.put(const IdentityEntry(id: 'i-key', name: 'Deploy', username: 'deploy', keyId: 'k1'));
    await v.put(IdentityEntry(id: 'i-pw', name: 'Admin', username: 'admin', password: adminPassword));
    await v.put(const GroupEntry(id: 'g1', name: 'Production', identityId: 'i-key', username: 'ops'));
    return v;
  }))!;

  testWidgets("an identity decides who signs in: the host's, else the group's", (tester) async {
    final vault = await openVault(tester);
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

    const inGroup = HostEntry(id: 'h1', name: 'Web', group: 'Production', host: 'web.example.com', username: 'root');
    var target = (await connectionTargetFor(context, vault, inGroup))!;
    expect((target.username, target.privateKey == deployKey, target.password == null), ('root', true, true));
    final nameless = inGroup.copyWith(username: '');
    expect((await connectionTargetFor(context, vault, nameless))!.username, 'deploy');

    // Its own identity wins over the group's.
    final own = HostEntry.fromJson('h2', {...inGroup.dataJson(), 'identity_id': 'i-pw'});
    target = (await connectionTargetFor(context, vault, own))!;
    expect((target.username, target.privateKey == null, target.password == adminPassword), ('admin', true, true));

    // Changing the identity changes every host that uses it.
    await tester.runAsync(
      () => vault.put(IdentityEntry(id: 'i-pw', name: 'Admin', username: 'root', password: newAdminPassword)),
    );
    target = (await connectionTargetFor(context, vault, own))!;
    expect((target.username, target.password == newAdminPassword), ('root', true));

    // A deleted identity leaves the host's own fields.
    await tester.runAsync(() async {
      await vault.delete('i-pw');
      await vault.put(const GroupEntry(id: 'g1', name: 'Production'));
    });
    final plain = HostEntry(
      id: 'h3',
      name: 'Plain',
      group: 'Production',
      host: 'p.example.com',
      username: 'me',
      password: ownPassword,
      identityId: 'i-pw',
    );
    target = (await connectionTargetFor(context, vault, plain))!;
    expect((target.username, target.password == ownPassword), ('me', true));
  });

  testWidgets('signing in again as the same user stays with that user, also when an identity changes meanwhile', (
    tester,
  ) async {
    final vault = await openVault(tester);
    await tester.pumpWidget(app(const Scaffold()));
    ChosenSignIn? chosen;
    askSignIn(
      tester.element(find.byType(Scaffold)),
      vault,
      const ConnectionTarget(host: 'web.test', username: 'admin'),
      refused: 'refused',
      sameUser: true,
    ).then((answer) => chosen = answer).ignore();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Identity'));
    await tester.pumpAndSettle();
    expect(find.text('Admin (admin)'), findsOneWidget);
    await tester.runAsync(
      () => vault.put(IdentityEntry(id: 'i-pw', name: 'Admin', username: 'root', password: newAdminPassword)),
    );
    await tester.tap(find.byKey(const ValueKey('signInConnect')));
    await tester.pumpAndSettle();
    expect(chosen!.login.username, 'admin');
  });

  for (final (typed, kept) in [('deploy', 'deploy'), ('ops', '')]) {
    testWidgets("saving a later try as $typed stores '$kept' as the host's own username", (tester) async {
      final vault = await openVault(tester);
      const host = HostEntry(id: 'h', name: 'web', host: 'web.test', username: '', group: 'Office');
      await tester.runAsync(() => vault.putAll([const GroupEntry(id: 'g', name: 'Office', username: 'ops'), host]));
      await tester.pumpWidget(app(const Scaffold()));
      ChosenSignIn? chosen;
      askSignIn(
        tester.element(find.byType(Scaffold)),
        vault,
        ConnectionTarget(host: 'web.test', username: typed, hostId: 'h'),
        refused: 'refused',
      ).then((answer) => chosen = answer).ignore();
      await tester.pumpAndSettle();
      final password = testSecret();
      await tester.enterText(find.byKey(const ValueKey('askPassword')), password);
      await tester.tap(find.byKey(const ValueKey('saveSignIn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('signInConnect')));
      await tester.pumpAndSettle();
      await tester.runAsync(() {
        chosen!.login.onSignedIn!(const KnownHost(type: 'ssh-ed25519', fingerprint: 'SHA256:web'));
        return vault.flush();
      });
      final saved = vault.entry<HostEntry>('h')!;
      expect((saved.username, saved.password == password), (kept, true));
    });
  }

  testWidgets('identities are added in their page, and one in use is not deleted before its users are shown', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final vault = await openVault(tester);
    await tester.pumpWidget(app(IdentitiesPage(vault: vault)));
    await tester.pumpAndSettle();
    expect(find.text('deploy, key Deploy key · no hosts'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('addIdentity')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('identityName')), 'Backup');
    await tester.enterText(find.byKey(const ValueKey('identityUsername')), 'backup');
    await tester.tap(find.byKey(const ValueKey('saveIdentity')));
    // Saving encrypts off the test clock.
    for (var i = 0; i < 500 && find.byKey(const ValueKey('saveIdentity')).evaluate().isNotEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(vault.identities.map((x) => x.name), ['Admin', 'Backup', 'Deploy']);
    expect(find.text('backup, password asked each time · no hosts'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('identityMenu-Deploy')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('deleteIdentity')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('usedBy')), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(vault.identities.length, 3);
  });

  testWidgets('an identity with a key and a password brings both, also when signing in again', (tester) async {
    final vault = await openVault(tester);
    final password = testSecret();
    await tester.runAsync(
      () => vault.putAll([
        const IdentityEntry(id: 'i-pw', name: 'Admin', username: 'admin'),
        IdentityEntry(id: 'i-key', name: 'Deploy', username: 'deploy', keyId: 'k1', password: password),
      ]),
    );
    await tester.pumpWidget(app(const Scaffold()));
    final context = tester.element(find.byType(Scaffold));
    final host = HostEntry.fromJson('h', {
      ...const HostEntry(id: 'h', name: 'web', host: 'web.test', username: '').dataJson(),
      'identity_id': 'i-key',
    });
    final target = (await connectionTargetFor(context, vault, host))!;
    expect((target.privateKey == deployKey, target.password == password), (true, true));

    ChosenSignIn? chosen;
    const plain = ConnectionTarget(host: 'web.test', username: 'deploy');
    askSignIn(context, vault, plain, refused: 'refused', sameUser: true).then((answer) => chosen = answer).ignore();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Identity'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('signInConnect')));
    await tester.pumpAndSettle();
    expect((chosen!.login.privateKey == deployKey, chosen!.login.password == password), (true, true));
  });

  testWidgets('typing a username suggests the identities, and choosing one uses it', (tester) async {
    tester.view.physicalSize = const Size(1000, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final vault = await openVault(tester);
    await tester.pumpWidget(app(HostEditorPage(vault: vault)));
    await tester.pumpAndSettle();
    final username = find.byKey(const ValueKey('username'));
    await tester.tap(username);
    await tester.enterText(username, 'dep');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('suggestIdentity-Admin')), findsNothing);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(username, findsOneWidget, reason: 'Enter keeps what was typed');
    await tester.enterText(username, 'depl');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('suggestIdentity-Deploy')));
    await tester.pumpAndSettle();
    expect(username, findsNothing);
    expect(find.text('deploy, key Deploy key'), findsOneWidget);
  });

  testWidgets('a host that chooses an identity hides its own credentials and saves the choice', (tester) async {
    tester.view.physicalSize = const Size(1000, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final vault = await openVault(tester);
    await tester.pumpWidget(app(HostEditorPage(vault: vault)));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('username')), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('hostName')), 'Box');
    await tester.enterText(find.byKey(const ValueKey('host')), 'box.example.com');
    await tester.tap(find.byKey(const ValueKey('hostIdentity')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Admin').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('username')), findsNothing);
    expect(find.text('admin, saved password'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('saveHost')));
    for (var i = 0; i < 500 && find.byKey(const ValueKey('saveHost')).evaluate().isNotEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(vault.hosts.single.identityId, 'i-pw');
  });
}
