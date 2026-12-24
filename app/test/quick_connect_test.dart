import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/ui/command_palette.dart';
import 'package:tildeck/ui/connect_form.dart';
import 'package:tildeck/ui/quick_connect.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/ssh/quick_target.dart';
import 'package:tildeck/ui/save_after_connecting.dart';
import 'package:tildeck/vault/models.dart';

import 'generated_keys.dart';
import 'hosts_support.dart';
import 'test_secrets.dart';

void main() {
  testWidgets('an address typed in the search connects on Enter, asking only for what is missing', (tester) async {
    final typed = testSecret();
    final vault = await tester.vaultWith([sampleHost('web')]);
    final opened = await tester.showHosts(vault);
    await tester.type('hostSearch', 'ssh root@10.0.0.7 -p 2222');
    expect(byKey('quickTarget'), findsOneWidget);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await tester.type('askPassword', typed);
    await tester.tapKey('signInConnect');
    final target = opened.single;
    expect((target.host, target.port, target.username), ('10.0.0.7', 2222, 'root'));
    expect(target.password == typed, isTrue);
    expect(vault.hosts, hasLength(1), reason: 'nothing is saved without asking');
  });

  testWidgets('an address that is already saved connects with its saved sign-in', (tester) async {
    final vault = await tester.vaultWith([sampleHost('web')]);
    final opened = await tester.showHosts(vault);
    await tester.type('hostSearch', 'ops@web.example.com');
    await tester.tapKey('quickTarget');
    expect(opened.single.hostId, 'web');
  });

  testWidgets('the command palette offers the typed address first', (tester) async {
    QuickTarget? chosen;
    await tester.pumpWidget(
      localized(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showCommandPalette(context, [
              PaletteItem(icon: Icons.dns, title: 'web', kind: 'Connect', run: () {}),
            ], quick: (query) => quickConnectItem(AppLocalizations.of(context), query, (target) => chosen = target)),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.type('paletteQuery', 'telnet 10.0.0.2 2023');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect((chosen?.host, chosen?.port, chosen?.telnet), ('10.0.0.2', 2023, true));
  });

  group('the quick connect form', () {
    Future<List<ConnectionTarget>> show(WidgetTester tester, List<VaultEntry> entries) async {
      tester.window(phoneScreen);
      final vault = await tester.vaultWith(entries);
      final opened = <ConnectionTarget>[];
      await tester.pumpWidget(
        localized(
          Scaffold(
            body: ConnectForm(vault: vault, onConnect: opened.add),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return opened;
    }

    testWidgets('shows the user and the port of the address while it is typed', (tester) async {
      await show(tester, const []);
      String shown(String key) => tester
          .widget<EditableText>(find.descendant(of: byKey(key), matching: find.byType(EditableText)))
          .controller
          .text;
      await tester.type('host', 'root@web.example.com:2222');
      expect((shown('port'), shown('username')), ('2222', 'root'));
      expect(shown('host'), 'root@web.example.com:2222');
    });

    testWidgets('connects with an empty password, through a jump host', (tester) async {
      final opened = await show(tester, [sampleHost('jump')]);
      await tester.type('host', 'root@router.example.com');
      await tester.openPart('quickRoute');
      await tester.choose('jumpHost', 'jump');
      await tester.tapKey('connect');
      expect((opened.single.username, opened.single.password), ('root', ''));
      expect(opened.single.jump?.host, 'jump.example.com');
    });

    testWidgets('uses a saved key or an identity', (tester) async {
      final keyText = testSecret();
      final opened = await show(tester, [
        KeyEntry(id: 'k', name: 'Laptop', privateKey: keyText),
        const IdentityEntry(id: 'i', name: 'Office account', username: 'office', keyId: 'k'),
      ]);
      await tester.type('host', 'root@web.example.com');
      await tester.tap(find.text('Key'));
      await tester.pumpAndSettle();
      await tester.tapKey('connect');
      expect((opened.last.username, opened.last.privateKey == keyText), ('root', true));

      await tester.type('host', 'web.example.com');
      await tester.tap(find.text('Identity'));
      await tester.pumpAndSettle();
      await tester.tapKey('connect');
      expect((opened.last.username, opened.last.privateKey == keyText), ('office', true));
    });
  });

  testWidgets('a pasted PuTTY key signs in after its passphrase', skip: keyFilesSkip != null, (tester) async {
    tester.window(phoneScreen);
    final vault = await tester.vaultWith([]);
    final opened = <ConnectionTarget>[];
    await tester.pumpWidget(
      localized(
        Scaffold(
          body: ConnectForm(vault: vault, onConnect: opened.add),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.type('host', 'root@web.example.com');
    await tester.tap(find.text('Key'));
    await tester.pumpAndSettle();
    await tester.type('privateKey', keyFile('rsa-v3-argon2i.ppk'));
    await tester.tapKey('connect');
    expect(opened, isEmpty);
    expect(find.text('This PuTTY key is protected: enter its passphrase.'), findsOneWidget);
    await tester.type('passphrase', keyFilePassphrase);
    await tester.tap(byKey('connect'));
    for (var i = 0; i < 1000 && opened.isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(opened.single.privateKey, startsWith('-----BEGIN OPENSSH'));
  });

  testWidgets('a pasted OpenSSL key signs in, and is saved with the host in OpenSSH form', (tester) async {
    tester.window(phoneScreen);
    final vault = await tester.vaultWith([]);
    final opened = <ConnectionTarget>[];
    await tester.pumpWidget(
      localized(
        Scaffold(
          body: ConnectForm(vault: vault, onConnect: opened.add),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.type('host', 'root@web.example.com');
    await tester.tap(find.text('Key'));
    await tester.pumpAndSettle();
    await tester.type('privateKey', 'ssh-ed25519 AAAA');
    await tester.tapKey('connect');
    expect(opened, isEmpty);
    expect(find.textContaining('public half of a key'), findsOneWidget);
    await tester.type('privateKey', openSslEd25519Key());
    await tester.tap(byKey('connect'));
    for (var i = 0; i < 1000 && opened.isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(opened.single.privateKey, startsWith('-----BEGIN OPENSSH'));
  });

  testWidgets('a host that was not saved is offered for saving once it connects, with the password that worked', (
    tester,
  ) async {
    final vault = await tester.vaultWith([]);
    final password = testSecret();
    const target = ConnectionTarget(host: 'web.example.com', username: 'root');
    rememberUnsaved(
      target,
      UnsavedHost(
        HostEntry(
          id: 'new',
          name: 'web.example.com',
          host: 'web.example.com',
          username: 'root',
          password: testSecret(),
        ),
      ),
    );
    final session = TerminalSession(target);
    addTearDown(session.dispose);
    await tester.pumpWidget(
      localized(
        Scaffold(
          body: SaveOffer(vault: vault, session: session),
        ),
      ),
    );
    expect(byKey('offerToSave'), findsNothing, reason: 'not before it connects');
    session.state = SessionState.closed;
    session.notifyListeners();
    session.target = signingInAs(target, ChosenSignIn(LoginDetails(username: target.username, password: password)));
    session.state = SessionState.connected;
    session.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.textContaining('password'), findsOneWidget, reason: 'it says that the password is saved too');
    await tester.tap(find.text('Save'));
    await tester.saved();
    expect((vault.hosts.single.host, vault.hosts.single.password == password), ('web.example.com', true));
  });
}
