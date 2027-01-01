import 'dart:async';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ssh/keys.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/security_key_pair.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/teams/team_event.dart';
import 'package:tildeck/teams/teams.dart';
import 'package:tildeck/ui/edit_failed_host.dart';
import 'package:tildeck/ui/file_drop.dart';
import 'package:tildeck/ui/identities_page.dart';
import 'package:tildeck/ui/identity_editor.dart';
import 'package:tildeck/ui/item_card.dart';
import 'package:tildeck/ui/keys_page.dart';
import 'package:tildeck/ui/known_hosts_page.dart';
import 'package:tildeck/ui/password_picker.dart';
import 'package:tildeck/ui/security_key_dialog.dart';
import 'package:tildeck/vault/device_keys.dart';
import 'package:tildeck/vault/host_settings.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'fake_device_keys.dart';
import 'fake_security_keys.dart';
import 'hosts_support.dart';
import 'shared_vault_ui_support.dart';
import 'teams_support.dart';
import 'test_secrets.dart';

KeyEntry keyFrom(String pem, String id, String name, {String? passphrase}) {
  final info = readKey(pem, passphrase: passphrase)!;
  return KeyEntry(
    id: id,
    name: name,
    privateKey: pem,
    passphrase: passphrase,
    keyType: info.type,
    fingerprint: info.fingerprint,
    publicKey: info.publicKey,
  );
}

Future<KeyEntry> newKey(String id, String name, {String passphrase = ''}) async => keyFrom(
  await generateKey(KeyKind.ed25519, (await VaultCrypto.load()).sodium, name, passphrase: passphrase),
  id,
  name,
  passphrase: passphrase.isEmpty ? null : passphrase,
);

class _InstallSession implements SSHSession {
  final _stdin = StreamController<Uint8List>()..stream.listen((_) {});

  @override
  Stream<Uint8List> get stdout => Stream.value(Uint8List.fromList('tildeck-key-added'.codeUnits));

  @override
  Stream<Uint8List> get stderr => const Stream.empty();

  @override
  StreamSink<Uint8List> get stdin => _stdin.sink;

  @override
  Future<void> get done async {}

  @override
  void write(Uint8List data) {}

  @override
  void close() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Server implements SSHClient {
  @override
  String get username => 'noam';

  @override
  String? get remoteVersion => null;

  @override
  Future<void> close() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      invocation.memberName == #execute ? Future<SSHSession>.value(_InstallSession()) : super.noSuchMethod(invocation);
}

void main() {
  Future<void> show(WidgetTester tester, Widget page, {Size size = desktopWindow}) async {
    tester.window(size);
    await tester.pumpWidget(localized(page));
    await tester.pumpAndSettle();
  }

  Future<KeyEntry> aKey(WidgetTester tester, String id, String name, {String passphrase = ''}) =>
      tester.outside(() => newKey(id, name, passphrase: passphrase));

  Finder badgeOf(TeamDevice device, String card) =>
      find.descendant(of: byKey(card), matching: byKey('vaultBadge-${device.shared.vaultId}'));

  void expectVault(String name) =>
      expect(find.descendant(of: byKey('chooseVault'), matching: find.text(name)), findsOneWidget);

  Future<void> closeMenu(WidgetTester tester) async {
    await tester.tapAt(Offset.zero);
    await tester.pumpAndSettle();
  }

  Future<void> pressDelete(WidgetTester tester) async {
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.saved();
  }

  group('keys', () {
    testWidgets('of every vault are listed with a badge, and the switcher shows one vault', (tester) async {
      final web = await aKey(tester, 'web', 'Web'), own = await aKey(tester, 'own', 'Own');
      final dana = await tester.withSharedVault([web], personal: [own]);
      await show(tester, KeysPage(vault: dana.vault));
      expect(badgeOf(dana, 'key-Web'), findsOneWidget);
      expect(badgeOf(dana, 'key-Own'), findsNothing);
      await tester.tapKey('showVault-personal');
      expect((byKey('key-Web').evaluate().length, byKey('key-Own').evaluate().length), (0, 1));
      await tester.tapKey('showVault-${dana.shared.vaultId}');
      expect((byKey('key-Web').evaluate().length, byKey('key-Own').evaluate().length), (1, 0));
    });

    testWidgets('without a team say nothing about vaults', (tester) async {
      final vault = await tester.vaultWith([await aKey(tester, 'own', 'Own')]);
      await show(tester, KeysPage(vault: vault));
      expect(byKey('vaultSwitcher'), findsNothing);
      await tester.tapKey('keyMenu-Own');
      expect(byKey('keyCopyToVault'), findsNothing);
      await tester.tapKey('keyDetails');
      expect(byKey('vaultOfEntry'), findsNothing);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await tester.tapKey('addKey');
      await tester.tapKey('generateKey');
      expect(byKey('chooseVault'), findsNothing);
    });

    testWidgets('a new one goes to the vault that is shown, or to the one chosen in the dialog', (tester) async {
      final dana = await tester.withSharedVault([sampleHost('web')]);
      await show(tester, KeysPage(vault: dana.vault));
      await tester.tapKey('showVault-${dana.shared.vaultId}');
      Future<void> generate(String name, {String? inVault}) async {
        await tester.tapKey('addKey');
        await tester.tapKey('generateKey');
        expectVault('Production');
        await tester.type('keyName', name);
        if (inVault != null) await tester.choose('chooseVault', inVault);
        await tester.tapKey('generate');
      }

      await generate('Shared');
      await generate('Mine', inVault: 'Personal');
      expect(dana.shared.keys.map((key) => key.name), ['Shared']);
      expect(dana.vault.keys.map((key) => key.name), ['Mine']);
    });

    testWidgets('in a shared vault come without the choices for keys in hardware', (tester) async {
      final dana = await tester.withSharedVault([sampleHost('web')]);
      final deviceKeys = DeviceKeys.attach(dana.vault, FakeChips(), DeviceSettingsStore());
      addTearDown(deviceKeys.detach);
      Widget withHardware(Widget page) => SecurityKeysScope(keys: FakeSecurityKeys(), child: page);
      List<bool> offered(String device, String security) => [
        byKey(device).evaluate().isNotEmpty,
        byKey(security).evaluate().isNotEmpty,
      ];

      await show(tester, withHardware(KeysPage(vault: dana.vault)));
      await tester.tapKey('addKey');
      expect(offered('createDeviceKeyChoice', 'createOnSecurityKeyChoice'), [true, true]);
      await closeMenu(tester);
      await tester.tapKey('showVault-${dana.shared.vaultId}');
      await tester.tapKey('addKey');
      expect(offered('createDeviceKeyChoice', 'createOnSecurityKeyChoice'), [false, false]);
      await closeMenu(tester);

      for (final (vault, hardware) in [(dana.vault, true), (dana.shared, false)]) {
        final (id, editor) = identityEditor(vault);
        await show(tester, withHardware(KeyedSubtree(key: ValueKey(id), child: editor())));
        await tester.tapKey('identityAddKey');
        expect(offered('identityDeviceKey', 'identitySecurityKey'), [hardware, hardware]);
        await closeMenu(tester);
      }
    });

    testWidgets('that need a security key are refused by a shared vault and kept in the personal one', (tester) async {
      final pem = (await tester.outside(
        () => FakeSecurityKeys().newKey(SecurityKeyKind.ed25519, needsPin: false),
      )).toPem();
      final dana = await tester.withSharedVault([sampleHost('web')], personal: [keyFrom(pem, 'old', 'Old')]);
      await show(tester, KeysPage(vault: dana.vault));
      await tester.tapKey('keyMenu-Old');
      expect(byKey('keyCopyToVault'), findsNothing);
      await closeMenu(tester);
      await tester.tapKey('showVault-${dana.shared.vaultId}');
      await tester.tapKey('addKey');
      await tester.tapKey('importKey');
      await tester.type('keyName', 'YubiKey');
      await tester.type('keyPem', pem);
      await tester.tapKey('saveKey');
      expect(find.textContaining('works only with its security key'), findsOneWidget);
      expect(dana.shared.keys, isEmpty);
      await tester.choose('chooseVault', 'Personal');
      expect(byKey('dialogProblem'), findsNothing);
      await tester.tapKey('saveKey');
      expect(dana.vault.keys.map((key) => key.name), ['Old', 'YubiKey']);
    });

    testWidgets('of two vaults are deleted together, and one undo brings them back', (tester) async {
      final same = await aKey(tester, 'k', 'Web'), own = KeyEntry.fromJson('k', {...same.dataJson(), 'name': 'Own'});
      HostEntry using(String name) =>
          HostEntry(id: name, name: name, host: name, username: 'ops', auth: HostAuth.key, keyId: 'k');
      final dana = await tester.withSharedVault([same, using('shared-host')], personal: [own, using('own-host')]);
      await show(tester, KeysPage(vault: dana.vault));
      await tester.selectAllWithKeys();
      expect(find.text('2 selected'), findsOneWidget);
      expect(byKey('copyToVaultSelected'), findsNothing, reason: 'they are in two vaults');
      await pressDelete(tester);
      for (final host in ['own-host', 'shared-host']) {
        expect(find.textContaining(host, findRichText: true), findsOneWidget);
      }
      await tester.tapKey('deleteUsed');
      expect([...dana.vault.keys, ...dana.shared.keys], isEmpty);
      await tester.tap(find.text('Undo'));
      await tester.saved();
      expect([dana.vault.keys.single.name, dana.shared.keys.single.name], ['Own', 'Web']);

      await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'openKey-Web');
      expect(byKey('copyToVaultSelected'), findsOneWidget);
    });

    testWidgets('show a reader the public half and offer nothing that changes or reveals the rest', (tester) async {
      String? clipboard;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') clipboard = (call.arguments as Map)['text'] as String;
        return null;
      });
      final web = await aKey(tester, 'web', 'Web', passphrase: testSecret());
      final noam = await tester.withSharedVault([web], role: TeamRole.reader);
      await show(tester, KeysPage(vault: noam.vault));
      await tester.tapKey('keyMenu-Web');
      expect(tester.widgetList<PopupMenuItem<String>>(find.byType(PopupMenuItem<String>)).map((item) => item.value), [
        'details',
        'copy',
      ]);
      await tester.tapKey('copyPublicKey');
      expect(clipboard, web.publicKey);

      await tester.tapKey('openKey-Web');
      final dialog = find.byType(AlertDialog);
      for (final text in [web.fingerprint!, web.publicKey!]) {
        expect(find.descendant(of: dialog, matching: find.text(text)), findsOneWidget);
      }
      expect(
        find.descendant(of: dialog, matching: find.text('Web')),
        findsNWidgets(2),
        reason: 'name and comment',
      );
      expect(find.descendant(of: dialog, matching: find.byType(EditableText)), findsNothing);
      for (final action in ['renameKey', 'passphraseSaved', 'changePassphrase', 'saveKeyName']) {
        expect(byKey(action), findsNothing, reason: action);
      }
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();

      await tester.selectAllWithKeys();
      await tester.tapHolding(LogicalKeyboardKey.controlLeft, 'openKey-Web');
      expect(byKey('selectionBar'), findsNothing);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await pressDelete(tester);
      expect(noam.shared.keys, hasLength(1));

      bool takesFiles() => tester.widget<FileDrop>(find.byType(FileDrop)).onDropped != null;
      expect(takesFiles(), isTrue, reason: 'a dropped file goes to the personal vault');
      await tester.tapKey('showVault-${noam.shared.vaultId}');
      expect(takesFiles(), isFalse);
      expect(tester.widget<HeaderAddButton>(byKey('addKey')).onPressed, isNull);
    });

    testWidgets('are searched on in the vault that is shown next', (tester) async {
      final dana = await tester.withSharedVault(
        [await aKey(tester, 'web', 'Web')],
        personal: [await aKey(tester, 'own', 'Own')],
      );
      await show(tester, KeysPage(vault: dana.vault));
      await tester.type('searchKeys', 'web');
      await tester.tapKey('showVault-personal');
      expect(byKey('searchKeys'), findsOneWidget);
      expect(byKey('openKey-Web'), findsNothing);
      await tester.tapKey('showVault-${dana.shared.vaultId}');
      expect(byKey('openKey-Web'), findsOneWidget);
    });

    testWidgets('close their editor on a phone when the vault is gone, and say so', (tester) async {
      final dana = await tester.withSharedVault([const IdentityEntry(id: 'ops', name: 'ops', username: 'deploy')]);
      await show(tester, IdentitiesPage(vault: dana.vault), size: const Size(400, 900));
      await tester.tapKey('identity-ops');
      await tester.type('identityUsername', 'root');
      await tester.runAsync(() => dana.teams.deleteSharedVault(dana.team.id, dana.shared.vaultId));
      await tester.pumpAndSettle();
      expect(byKey('identityUsername'), findsNothing);
      expect(find.text(lookupAppLocalizations(const Locale('en')).teamErrorVaultGone), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('lose their editor at once when the user becomes a reader', (tester) async {
      final dana = await tester.withSharedVault([await aKey(tester, 'web', 'Web')]);
      await show(tester, KeysPage(vault: dana.vault));
      await tester.tapKey('openKey-Web');
      expect(byKey('changePassphrase'), findsOneWidget);
      dana.shared.role = TeamRole.reader;
      await tester.pumpAndSettle();
      expect(byKey('changePassphrase'), findsNothing);
      expect(byKey('renameKey'), findsNothing);
    });

    for (final role in [TeamRole.editor, TeamRole.reader]) {
      testWidgets('are installed by the ${role.name} on a host of their own vault', (tester) async {
        final web = sampleHost('web'), home = sampleHost('home');
        final noam = await tester.withSharedVault(
          [await aKey(tester, 'key', 'Web key'), web],
          role: role,
          personal: [home],
        );
        final asked = <String?>[];
        Future<SSHClient> connect(BuildContext context, HostPlace place) async {
          asked.add(place.vault.refTo(place.host.id));
          return _Server();
        }

        await show(tester, KeysPage(vault: noam.vault, connect: connect, check: (context, place) async => true));
        await tester.tapKey('keyMenu-Web key');
        await tester.tapKey('installKey');
        await tester.tap(byKey('installHost'));
        await tester.pumpAndSettle();
        expect(find.text('home'), findsNothing);
        await tester.tap(find.text('web').last);
        await tester.pumpAndSettle();
        await tester.tapKey('installKeyButton');
        expect(byKey('installWorks'), findsOneWidget);
        expect(asked, [noam.refTo(web)]);
        final mayChange = role == TeamRole.editor;
        expect(byKey('useInstalledKey'), mayChange ? findsOneWidget : findsNothing);
        if (!mayChange) return;
        await tester.tapKey('useInstalledKey');
        expect(noam.shared.hosts.single.keyId, 'key');
      });
    }

    testWidgets('are checked alone on a host where every user signs in with their own details', (tester) async {
      final web = sampleHost('web').copyWith(group: 'Office', ownSignIn: () => true);
      final office = GroupEntry(id: 'g', name: 'Office', username: 'deploy', password: testSecret());
      final dana = await tester.withSharedVault([await aKey(tester, 'key', 'Web key'), web, office]);
      final checked = <SignIn>[];
      await show(
        tester,
        KeysPage(
          vault: dana.vault,
          connect: (context, place) async => _Server(),
          check: (context, place) async {
            checked.add(SignIn.of(place.vault, place.host));
            return true;
          },
        ),
      );
      await tester.tapKey('keyMenu-Web key');
      await tester.tapKey('installKey');
      await tester.tapKey('installKeyButton');
      expect((checked.single.username, checked.single.keyId, checked.single.password), ('noam', 'key', null));
      expect(byKey('useInstalledKey'), findsNothing);
    });
  });

  group('identities', () {
    IdentityEntry identity(String id, {String? keyId}) =>
        IdentityEntry(id: id, name: id, username: 'deploy', password: testSecret(), keyId: keyId);

    testWidgets('of every vault are listed, counted and edited in their own vault', (tester) async {
      final shared = identity('ops', keyId: 'k'), own = identity('own');
      final dana = await tester.withSharedVault(
        [shared, await aKey(tester, 'k', 'Web key'), sampleHost('web').copyWith(identityId: () => 'ops')],
        personal: [own],
      );
      await show(tester, IdentitiesPage(vault: dana.vault));
      expect(badgeOf(dana, 'identity-ops'), findsOneWidget);
      expect(find.text('deploy, key Web key, saved password · 1 host'), findsOneWidget);
      await tester.tapKey('identity-ops');
      expect(find.descendant(of: byKey('vaultOfEntry'), matching: find.text('Production')), findsOneWidget);
      await tester.type('identityUsername', 'root');
      await tester.tapKey('saveIdentity');
      expect(dana.shared.identities.single.username, 'root');
      expect(dana.vault.identities.single.username, 'deploy');
    });

    testWidgets('a new one moves to another vault until something is typed', (tester) async {
      final dana = await tester.withSharedVault([identity('ops')]);
      await show(tester, IdentitiesPage(vault: dana.vault));
      await tester.tapKey('showVault-${dana.shared.vaultId}');
      await tester.tapKey('addIdentity');
      expectVault('Production');
      await tester.choose('chooseVault', 'Personal');
      expectVault('Personal');
      await tester.type('identityName', 'Mine');
      expect(byKey('chooseVault'), findsNothing);
      await tester.type('identityUsername', 'me');
      await tester.tapKey('saveIdentity');
      expect(dana.vault.identities.map((one) => one.name), ['Mine']);
      expect(dana.shared.identities.map((one) => one.name), ['ops']);
    });

    testWidgets('show a reader how each one signs in, and never an editor', (tester) async {
      final ops = identity('ops');
      final noam = await tester.withSharedVault([ops], role: TeamRole.reader);
      for (final size in [desktopWindow, phoneScreen]) {
        await show(
          tester,
          IdentitiesPage(key: ValueKey(size), vault: noam.vault),
          size: size,
        );
        expect(find.text('deploy, saved password · no hosts'), findsOneWidget);
        expect(byKey('identityMenu-ops'), findsNothing);
        await tester.tapKey('identity-ops');
        await tester.longPress(byKey('identity-ops'));
        await tester.pumpAndSettle();
        expect(byKey('identityPassword'), findsNothing);
        expect(byKey('selectionBar'), findsNothing);
      }
      await tester.ensureVisible(byKey('showVault-${noam.shared.vaultId}'));
      await tester.tapKey('showVault-${noam.shared.vaultId}');
      expect(tester.widget<HeaderAddButton>(byKey('addIdentity')).onPressed, isNull);
    });

    testWidgets('left unfinished are opened again, but not for someone who became a reader', (tester) async {
      for (final role in [TeamRole.editor, TeamRole.reader]) {
        final dana = await tester.withSharedVault([identity('ops')]);
        dana.shared
          ..keepUnfinished(identity('ops').changedBy({'name': ''}) as IdentityEntry)
          ..role = role;
        await show(tester, IdentitiesPage(key: UniqueKey(), vault: dana.vault));
        expect(byKey('identityPassword'), role == TeamRole.editor ? findsOneWidget : findsNothing);
      }
    });

    testWidgets('are copied only by those who can change their vault', (tester) async {
      final dana = await tester.withSharedVault([identity('ops')], personal: [identity('own')]);
      await show(tester, IdentitiesPage(vault: dana.vault));
      for (final name in ['ops', 'own']) {
        await tester.tapKey('identityMenu-$name');
        expect(byKey('identityCopyToVault'), findsOneWidget);
        await closeMenu(tester);
      }
    });
  });

  group('known servers', () {
    const key = KnownHost(type: 'ssh-ed25519', fingerprint: 'SHA256:first');
    KnownHostEntry known(String id) =>
        KnownHostEntry(id: id, host: '$id.example.com', port: 22, keyType: key.type, fingerprint: key.fingerprint);

    testWidgets('of every vault are listed, and removed where the user can change the vault', (tester) async {
      final dana = await tester.withSharedVault([known('web')], personal: [known('home')]);
      await show(tester, KnownHostsPage(vault: dana.vault));
      expect(badgeOf(dana, 'knownHost-web.example.com'), findsOneWidget);
      expect(badgeOf(dana, 'knownHost-home.example.com'), findsNothing);
      await tester.selectAllWithKeys();
      await pressDelete(tester);
      expect([...dana.vault.knownHosts, ...dana.shared.knownHosts], isEmpty);
      await tester.tap(find.text('Undo'));
      await tester.saved();
      expect((dana.vault.knownHosts.length, dana.shared.knownHosts.length), (1, 1));
      await tester.tapKey('addAsHost-web.example.com');
      await tester.type('username', 'ops');
      await tester.tapKey('saveHost');
      expect(dana.shared.hosts.single.host, 'web.example.com');
      expect(dana.vault.hosts, isEmpty);
    });

    testWidgets('let a reader remove only the keys they trusted themselves', (tester) async {
      final noam = await tester.withSharedVault([known('web')], role: TeamRole.reader);
      await tester.runAsync(
        () => VaultKnownHosts(noam.vault).trust(('db.example.com', 22, sharedVault: noam.shared.vaultId), key),
      );
      await show(tester, KnownHostsPage(vault: noam.vault));
      expect(byKey('forget-web.example.com'), findsNothing);
      expect(byKey('addAsHost-web.example.com'), findsNothing);
      expect(byKey('addAsHost-db.example.com'), findsNothing);
      expect(badgeOf(noam, 'knownHost-db.example.com'), findsOneWidget);
      expect(find.textContaining('Trusted only by you'), findsOneWidget);

      await tester.tapKey('showVault-personal');
      expect(byKey('knownHost-db.example.com'), findsNothing, reason: 'it counts for the shared vault only');
      await tester.tapKey('showVault-all');
      await tester.selectAllWithKeys();
      expect(find.text('1 selected'), findsOneWidget);
      await tester.tapKey('deleteSelected');
      expect(noam.vault.readerKnownHosts, isEmpty);
      expect(noam.shared.knownHosts, hasLength(1));
      await tester.tap(find.text('Undo'));
      await tester.saved();
      expect(noam.vault.readerKnownHosts, hasLength(1));
    });
  });

  group('in a session to a shared host', () {
    TerminalSession sessionTo(TeamDevice device, HostEntry host) => TerminalSession(
      ConnectionTarget(
        host: host.host,
        username: host.username,
        password: host.password,
        hostId: device.refTo(host),
        sharedVault: device.shared.vaultId,
      ),
    )..state = SessionState.connected;

    testWidgets('a failed connection opens the editor only for those who can change the host', (tester) async {
      final web = sampleHost('web');
      for (final role in [TeamRole.editor, TeamRole.reader]) {
        final noam = await tester.withSharedVault([web], role: role);
        final session = sessionTo(noam, web);
        addTearDown(session.dispose);
        expect(failedHostOf(noam.vault, session)?.host.id, role == TeamRole.editor ? 'web' : null);
      }
    });

    testWidgets('a password that a reader cannot see is not typed where it would show', (tester) async {
      final web = sampleHost('web');
      final noam = await tester.withSharedVault([web], role: TeamRole.reader);
      final session = sessionTo(noam, web);
      addTearDown(session.dispose);
      late BuildContext context;
      await show(
        tester,
        Scaffold(
          body: Builder(
            builder: (inside) {
              context = inside;
              return const SizedBox();
            },
          ),
        ),
      );
      Future<void> choose({required bool mayShow}) async {
        unawaited(choosePassword(context, session, const [], mayShow: mayShow));
        await tester.pumpAndSettle();
      }

      await choose(mayShow: false);
      expect(byKey('savedPassword-0'), findsNothing);
      expect(find.textContaining('only when the server asks for a password'), findsOneWidget);
      session.atPasswordPrompt = true;
      await choose(mayShow: false);
      expect(byKey('savedPassword-0'), findsOneWidget);
    });
  });
}
