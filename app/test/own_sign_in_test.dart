import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/teams/team_event.dart';
import 'package:tildeck/ui/connect_host.dart';
import 'package:tildeck/ui/host_actions.dart';
import 'package:tildeck/ui/sign_in_form.dart';
import 'package:tildeck/vault/copy_between_vaults.dart';
import 'package:tildeck/vault/host_csv.dart';
import 'package:tildeck/vault/host_settings.dart';
import 'package:tildeck/vault/known_passwords.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/own_sign_in.dart';
import 'package:tildeck/vault/usage.dart';
import 'package:tildeck/vault/vault.dart';

import 'hosts_support.dart';
import 'shared_vault_ui_support.dart';
import 'teams_support.dart';
import 'test_secrets.dart';

const _serverKey = KnownHost(type: 'ssh-ed25519', fingerprint: 'SHA256:server');
const _otherKey = KnownHost(type: 'ssh-ed25519', fingerprint: 'SHA256:other');

HostEntry _everyoneOnTheirOwn(HostEntry host) => host.copyWith(ownSignIn: () => true);

void main() {
  final ownKey = KeyEntry(id: 'mine', name: 'Mine', privateKey: testSecret(), publicKey: 'ssh-ed25519 AAAA');
  final withKey = IdentityEntry(id: 'noam-key', name: 'Noam', username: 'noam', keyId: ownKey.id);

  Future<BuildContext> pump(WidgetTester tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      localized(
        Scaffold(
          body: Builder(
            builder: (inside) {
              context = inside;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    return context;
  }

  Future<ConnectionTarget? Function()> connecting(
    WidgetTester tester,
    TeamDevice person,
    String hostId, {
    bool choosesSignInAgain = false,
  }) async {
    final context = await pump(tester);
    ConnectionTarget? target;
    connectionTargetFor(
      context,
      person.shared,
      person.shared.entry<HostEntry>(hostId)!,
      protocol: ConnectionProtocol.ssh,
      choosesSignInAgain: choosesSignInAgain,
    ).then((found) => target = found).ignore();
    await tester.pumpAndSettle();
    return () => target;
  }

  Future<void> signedIn(WidgetTester tester, TeamDevice person, ConnectionTarget target, KnownHost serverKey) =>
      tester.runAsync(() {
        target.onSignedIn!(serverKey);
        return person.vault.flush();
      });

  Future<ConnectionTarget> firstSignInWithPassword(
    WidgetTester tester,
    TeamDevice person,
    String hostId,
    String password, {
    String username = 'noam',
  }) async {
    final target = await connecting(tester, person, hostId);
    await tester.type('signInUsername', username);
    await tester.type('askPassword', password);
    await tester.tapKey('signInConnect');
    await signedIn(tester, person, target()!, _serverKey);
    return target()!;
  }

  group('a host where every user signs in with their own details', () {
    test('holds no password, key or identity for SSH, whoever wrote them', () {
      final host = HostEntry.fromJson('web', {
        ...sampleHost('web').dataJson(),
        'password': testSecret(),
        'key_id': 'k',
        'identity_id': 'i',
        'telnet': TelnetAccess(password: testSecret()).toJson(),
        'own_sign_in': true,
      });
      expect((host.password, host.keyId, host.identityId), (null, null, null));
      expect(host.overTelnet.password, isNotNull);
    });

    testWidgets('takes the option from its group and may turn it off', (tester) async {
      final web = sampleHost('web').copyWith(group: 'Office');
      final db = sampleHost('db').copyWith(group: 'Office', ownSignIn: () => false);
      const office = GroupEntry(id: 'g', name: 'Office', ownSignIn: true);
      expect(office.hasSettings, isTrue);
      final dana = await tester.withSharedVault([web, db, office], personal: [web, office.renamed('Office')]);
      expect(signsInAsTheUser(dana.shared, web), isTrue);
      expect(signsInAsTheUser(dana.shared, db), isFalse);
      expect(signsInAsTheUser(dana.vault, web), isFalse, reason: 'it means nothing in the personal vault');
      expect(SignIn.of(dana.shared, web).isLeftToTheUser, isTrue);
      expect(SignIn.of(dana.shared, db).password, db.password);
      expect(dana.shared.entry<HostEntry>(web.id)!.password, web.password, reason: 'only its own option removes it');
    });

    testWidgets('asks once, offers only what the user has, and remembers the identity', (tester) async {
      final ofTheVault = IdentityEntry(id: 'team', name: 'Team', username: 'deploy', password: testSecret());
      final web = _everyoneOnTheirOwn(sampleHost('web'));
      final noam = await tester.withSharedVault([web, ofTheVault], role: TeamRole.reader, personal: [ownKey, withKey]);
      final first = await connecting(tester, noam, web.id);
      await tester.tap(find.text('Identity'));
      await tester.pumpAndSettle();
      expect(find.text('Noam (noam)'), findsOneWidget);
      expect(find.text('Team (deploy)'), findsNothing);
      await tester.tapKey('signInConnect');
      expect((first()!.username, first()!.usesKey, first()!.password), ('noam', true, null));
      expect(noam.vault.ownSignInFor(noam.shared, web.id), isNull, reason: 'kept only once it worked');
      await signedIn(tester, noam, first()!, _serverKey);

      final again = await connecting(tester, noam, web.id);
      expect(byKey('signInConnect'), findsNothing);
      expect((again()!.username, again()!.privateKey == ownKey.privateKey), ('noam', true));
      expect(sshLinkFor(noam.shared, web), 'ssh://noam@${web.host}');
      expect(hostsToCsv(noam.shared), contains(web.username), reason: 'a file of the vault holds what the vault holds');
      expect(noam.shared.entry<HostEntry>(web.id)!.username, web.username);
      expect(noam.shared.entry<OwnSignInForSharedHostEntry>('mine'), isNull);

      await tester.runAsync(
        () => noam.vault.put(IdentityEntry(id: withKey.id, name: 'Noam', username: 'noam2', keyId: ownKey.id)),
      );
      expect((await connecting(tester, noam, web.id))()!.username, 'noam2');

      await tester.runAsync(() => noam.vault.delete(withKey.id));
      await connecting(tester, noam, web.id);
      expect(byKey('signInConnect'), findsOneWidget);
    });

    testWidgets('asks again when a chosen identity gets a password and no server is known for it', (tester) async {
      final web = _everyoneOnTheirOwn(sampleHost('web'));
      final noam = await tester.withSharedVault([web], role: TeamRole.reader, personal: [ownKey, withKey]);
      final first = await connecting(tester, noam, web.id);
      await tester.tap(find.text('Identity'));
      await tester.pumpAndSettle();
      await tester.tapKey('signInConnect');
      await signedIn(tester, noam, first()!, _serverKey);
      for (final keyId in [null, ownKey.id]) {
        await tester.runAsync(
          () => noam.vault.put(
            IdentityEntry(id: withKey.id, name: 'Noam', username: 'noam', password: testSecret(), keyId: keyId),
          ),
        );
        final target = await connecting(tester, noam, web.id);
        expect(byKey('signInConnect'), findsOneWidget);
        expect(target(), isNull);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
      }
    });

    testWidgets('asks nobody when questions are not wanted', (tester) async {
      final web = _everyoneOnTheirOwn(sampleHost('web'));
      final noam = await tester.withSharedVault([web], role: TeamRole.reader);
      expect(await connectionTargetFor(await pump(tester), noam.shared, web, asks: false), isNull);
    });

    testWidgets('lets a reader change working details from its menu, over SSH', (tester) async {
      final web =
          _everyoneOnTheirOwn(
                sampleHost('web'),
              ).changedBy({'telnet': const TelnetAccess().toJson(), 'opens_with_telnet': true})
              as HostEntry;
      final plain = sampleHost('plain');
      final noam = await tester.withSharedVault([web, plain], role: TeamRole.reader, personal: [ownKey]);
      await firstSignInWithPassword(tester, noam, web.id, testSecret());
      final opened = await tester.showHosts(noam.vault);
      await tester.tapKey('hostMenu-${noam.refTo(plain)}');
      expect(byKey('hostOwnSignIn'), findsNothing);
      await tester.tapAt(Offset.zero);
      await tester.pumpAndSettle();
      await tester.tapKey('hostMenu-${noam.refTo(web)}');
      await tester.tapKey('hostOwnSignIn');
      expect(tester.widget<TextField>(byKey('signInUsername')).controller!.text, 'noam');
      await tester.tap(find.text('Key'));
      await tester.pumpAndSettle();
      await tester.tapKey('signInConnect');
      final target = opened.single;
      expect((target.protocol, target.password, target.usesKey), (ConnectionProtocol.ssh, null, true));
      await signedIn(tester, noam, target, _serverKey);
      final choice = noam.vault.ownSignInFor(noam.shared, web.id)!;
      expect((choice.keyId, choice.password, choice.serverKey), (ownKey.id, null, null));
    });
  });

  group('an own password', () {
    final web = _everyoneOnTheirOwn(sampleHost('web'));
    final address = (web.host, web.port);

    testWidgets('goes by itself only to the server it was given to, whatever the shared vault trusts', (tester) async {
      final dana = await tester.withSharedVault([web]);
      final password = testSecret();
      await firstSignInWithPassword(tester, dana, web.id, password);
      final target = (await connecting(tester, dana, web.id))()!;
      expect((target.username, target.password == password), ('noam', true));
      await tester.runAsync(() async {
        final known = VaultKnownHosts(dana.vault);
        await known.trust((address.$1, address.$2, sharedVault: dana.shared.vaultId), _otherKey);
        final replaced = await known.checkFor(target, _otherKey);
        expect(
          (replaced.status, replaced.previous?.fingerprint, replaced.mayTrust),
          (HostKeyStatus.changed, _serverKey.fingerprint, true),
        );
        expect((await known.checkFor(target, _serverKey)).status, HostKeyStatus.changed);
      });
    });

    testWidgets('follows the same server to another address without a question', (tester) async {
      final dana = await tester.withSharedVault([web]);
      await firstSignInWithPassword(tester, dana, web.id, testSecret());
      await tester.runAsync(
        () => dana.shared.put(dana.shared.entry<HostEntry>(web.id)!.copyWith(host: 'moved.example.com')),
      );
      final target = (await connecting(tester, dana, web.id))()!;
      await tester.runAsync(() async {
        final known = VaultKnownHosts(dana.vault);
        expect(target.host, 'moved.example.com');
        expect((await known.checkFor(target, _serverKey)).status, HostKeyStatus.trusted);
        expect((await known.checkFor(target, _otherKey)).status, HostKeyStatus.changed);
        expect((await known.keyOf(target))?.fingerprint, _serverKey.fingerprint);
      });
    });

    testWidgets('is compared also when the option came after the connection was made', (tester) async {
      final plain = sampleHost('web');
      final dana = await tester.withSharedVault([web]);
      await firstSignInWithPassword(tester, dana, web.id, testSecret());
      await tester.runAsync(() => dana.shared.put(plain));
      final before = (await connecting(tester, dana, web.id))()!;
      expect(before.ownServerKey, isNull);
      await tester.runAsync(() => dana.shared.put(web));
      final context = await pump(tester);
      ConnectionTarget? again;
      signInAgain(
        context,
        dana.shared,
        before,
        problem: ConnectProblem.authFailed,
        via: null,
      ).then((found) => again = found).ignore();
      await tester.pumpAndSettle();
      await tester.type('askPassword', testSecret());
      await tester.tapKey('signInConnect');
      expect(again!.keyThatGetsThePassword?.fingerprint, _serverKey.fingerprint);
    });

    testWidgets('keeps the key of a server that the user accepted later', (tester) async {
      final dana = await tester.withSharedVault([web]);
      await firstSignInWithPassword(tester, dana, web.id, testSecret());
      await signedIn(tester, dana, (await connecting(tester, dana, web.id))()!, _otherKey);
      expect(dana.vault.ownSignInFor(dana.shared, web.id)!.serverKey?.fingerprint, _otherKey.fingerprint);
    });

    testWidgets('that was replaced is not brought back by an older connection', (tester) async {
      final dana = await tester.withSharedVault([web]);
      final older = await firstSignInWithPassword(tester, dana, web.id, testSecret());
      final newer = await connecting(tester, dana, web.id, choosesSignInAgain: true);
      await tester.type('signInUsername', 'noam2');
      await tester.type('askPassword', testSecret());
      await tester.tapKey('signInConnect');
      await signedIn(tester, dana, newer()!, _serverKey);
      await signedIn(tester, dana, older, _otherKey);
      final choice = dana.vault.ownSignInFor(dana.shared, web.id)!;
      expect((choice.username, choice.serverKey?.fingerprint), ('noam2', _serverKey.fingerprint));
    });

    testWidgets('stays with the server accepted last when an older connection returns to its own', (tester) async {
      final dana = await tester.withSharedVault([web]);
      final older = await firstSignInWithPassword(tester, dana, web.id, testSecret());
      await signedIn(tester, dana, (await connecting(tester, dana, web.id))()!, _otherKey);
      await signedIn(tester, dana, older, _serverKey);
      expect(dana.vault.ownSignInFor(dana.shared, web.id)!.serverKey?.fingerprint, _otherKey.fingerprint);
    });

    testWidgets('does not replace one that was chosen while it was connecting', (tester) async {
      final dana = await tester.withSharedVault([web]);
      final slow = await connecting(tester, dana, web.id);
      await tester.type('signInUsername', 'noam');
      await tester.type('askPassword', testSecret());
      await tester.tapKey('signInConnect');
      await firstSignInWithPassword(tester, dana, web.id, testSecret(), username: 'noam2');
      await signedIn(tester, dana, slow()!, _serverKey);
      expect(dana.vault.ownSignInFor(dana.shared, web.id)!.username, 'noam2');
    });

    testWidgets('chosen on two devices before they synced ends as one choice', (tester) async {
      final dana = await tester.withSharedVault([web]);
      OwnSignInForSharedHostEntry choice(String id, String username) => OwnSignInForSharedHostEntry(
        id: id,
        ownAccount: dana.shared.account,
        vault: dana.shared.vaultId,
        hostId: web.id,
        username: username,
        password: testSecret(),
        serverKey: _serverKey,
      );
      await tester.runAsync(() async {
        await dana.vault.putAll([choice('b', 'second'), choice('a', 'first')]);
        expect(OwnSignIn.of(dana.shared, web).username, 'first');
        await dana.vault.keepOwnSignIn(
          choice('', 'third'),
          serverKey: _serverKey,
          replacing: dana.vault.ownSignInFor(dana.shared, web.id),
        );
      });
      expect(
        [
          for (final id in ['a', 'b']) dana.vault.entry<OwnSignInForSharedHostEntry>(id)?.username,
        ],
        ['third', null],
      );
    });

    testWidgets('of another account is not used', (tester) async {
      final dana = await tester.withSharedVault([web]);
      await tester.runAsync(
        () => dana.vault.put(
          OwnSignInForSharedHostEntry(
            id: 'a',
            ownAccount: noamId,
            vault: dana.shared.vaultId,
            hostId: web.id,
            username: 'noam',
            password: testSecret(),
            serverKey: _serverKey,
          ),
        ),
      );
      expect(dana.vault.ownSignInFor(dana.shared, web.id), isNull);
    });

    testWidgets('is left out of logs like a saved one', (tester) async {
      final dana = await tester.withSharedVault([web]);
      final password = testSecret();
      await firstSignInWithPassword(tester, dana, web.id, password);
      expect(KnownPasswords(dana.vault, hostId: dana.refTo(web)).areIn('echo $password'), isTrue);
    });
  });

  testWidgets('turning the option on in the editor removes what the host has saved', (tester) async {
    final web = sampleHost('web');
    final dana = await tester.withSharedVault([web]);
    HostEntry saved() => dana.shared.entry<HostEntry>(web.id)!;
    await tester.showHosts(dana.vault);
    await tester.tapKey('hostMenu-${dana.refTo(web)}');
    await tester.tapKey('hostEdit');
    expect(byKey('password'), findsOneWidget);
    await tester.tapKey('ownSignIn');
    expect(byKey('password'), findsNothing);
    expect(byKey('keyChoice'), findsNothing);
    expect(byKey('hostIdentity'), findsNothing);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.saved();
    expect((saved().ownSignIn, saved().password), (true, null));
    await tester.tapKey('undoChanges');
    expect((saved().ownSignIn, saved().password), (null, web.password));
    for (var i = 0; i < 2; i++) {
      await tester.tapKey('ownSignIn');
      await tester.pump(const Duration(milliseconds: 600));
      await tester.saved();
    }
    expect((saved().ownSignIn, saved().password), (null, null), reason: 'turning it off does not bring it back');
  });

  testWidgets('turning it on again in a host that had turned it off also removes what it has saved', (tester) async {
    final web = sampleHost('web').copyWith(group: 'Office', ownSignIn: () => false);
    const office = GroupEntry(id: 'g', name: 'Office', ownSignIn: true);
    final dana = await tester.withSharedVault([web, office]);
    await tester.showHosts(dana.vault);
    await tester.tapKey('hostMenu-${dana.refTo(web)}');
    await tester.tapKey('hostEdit');
    await tester.tapKey('ownSignIn');
    await tester.pump(const Duration(milliseconds: 600));
    await tester.saved();
    final saved = dana.shared.entry<HostEntry>(web.id)!;
    expect((saved.ownSignIn, saved.password), (true, null));
  });

  testWidgets('deleting an own key or identity names the shared hosts that use it', (tester) async {
    final web = _everyoneOnTheirOwn(sampleHost('web')), plain = sampleHost('plain');
    final dana = await tester.withSharedVault([web, plain], personal: [ownKey, withKey]);
    expect(EntryUsers.of(dana.vault, {withKey.id}).hosts, isEmpty);
    final target = await connecting(tester, dana, web.id);
    await tester.tap(find.text('Identity'));
    await tester.pumpAndSettle();
    await tester.tapKey('signInConnect');
    await signedIn(tester, dana, target()!, _serverKey);
    expect(EntryUsers.of(dana.vault, {withKey.id}).hosts, [web.name]);
  });

  testWidgets('the personal vault has no such option', (tester) async {
    final vault = await tester.vaultWith([sampleHost('home')]);
    await tester.showHosts(vault);
    await tester.tapKey('hostMenu-home');
    expect(byKey('hostOwnSignIn'), findsNothing);
    await tester.tapKey('hostEdit');
    expect(byKey('ownSignIn'), findsNothing);
  });

  testWidgets('a sign-in that is set for several hosts also counts for one that had the option', (tester) async {
    final web = _everyoneOnTheirOwn(sampleHost('web'));
    final deploy = IdentityEntry(id: 'team', name: 'Team', username: 'deploy', password: testSecret());
    final dana = await tester.withSharedVault([web, deploy]);
    setSignInWithDialog(await pump(tester), dana.shared, [web]).ignore();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Team'));
    await tester.pumpAndSettle();
    await tester.saved();
    final saved = dana.shared.entry<HostEntry>(web.id)!;
    expect((saved.ownSignIn, SignIn.of(dana.shared, saved).username), (false, 'deploy'));
    await tester.runAsync(dana.sync);
  });

  testWidgets('a copy keeps the option in a shared vault and drops it in the personal one', (tester) async {
    final web = sampleHost('web').copyWith(group: 'Office');
    const office = GroupEntry(id: 'g', name: 'Office', ownSignIn: true);
    final dana = await tester.withSharedVault([web, office]);
    bool? copiedTo(Vault target) =>
        CopyPlan.of(dana.shared, [web]).copiesInto(target, const {}).entries.whereType<HostEntry>().single.ownSignIn;
    expect((copiedTo(dana.shared), copiedTo(dana.vault)), (true, null));
  });

  testWidgets('a copy in the personal vault signs in with the details of the user', (tester) async {
    final web = _everyoneOnTheirOwn(sampleHost('web'));
    final dana = await tester.withSharedVault([web]);
    final password = testSecret();
    await firstSignInWithPassword(tester, dana, web.id, password, username: 'dana');
    final copies = CopyPlan.of(dana.shared, [web]).copiesInto(dana.vault, const {});
    final copy = copies.entries.whereType<HostEntry>().single;
    expect((copy.username, copy.password == password), ('dana', true));
    expect(copies.ownDetails, isEmpty);
  });
}
