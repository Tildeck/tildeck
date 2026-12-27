import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ssh/keys.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/local_files.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ui/hosts_page.dart';
import 'package:tildeck/ui/identities_page.dart';
import 'package:tildeck/ui/key_editor.dart';
import 'package:tildeck/ui/key_passphrase_dialog.dart';
import 'package:tildeck/ui/keys_page.dart';
import 'package:tildeck/vault/device_keys.dart';
import 'package:tildeck/vault/key_passphrases.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'fake_certificates.dart';
import 'fake_device_keys.dart';
import 'golden_test.dart' show screen;
import 'keys_ui_test.dart' show waitFor;
import 'test_secrets.dart';

class PickOne extends LocalFiles {
  PickOne(this.name, this.bytes);
  final String name;
  final List<int> bytes;

  @override
  Future<List<PickedFile>> pickToUpload() async => [PickedFile(name, bytes.length, () => Stream.value(bytes))];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final passphrase = testSecret();
  final masterPassword = testSecret();

  late Directory dir;

  Future<PersonalVault> openVault(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('tildeck-keys')))!;
    addTearDown(() => dir.existsSync() ? dir.delete(recursive: true) : null);
    return (await tester.runAsync(() async {
      final v = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
      await v.load();
      await v.create(masterPassword);
      return v;
    }))!;
  }

  Future<KeyEntry> protectedKey(WidgetTester tester, PersonalVault vault, {required bool save}) async =>
      (await tester.runAsync(
        () async => addKey(
          vault,
          name: 'Work',
          pem: await generateKey(KeyKind.ecdsa256, vault.crypto.sodium, 'me@work', passphrase: passphrase),
          passphrase: passphrase,
          savePassphrase: save,
        ),
      ))!;

  Finder byKey(String key) => find.byKey(ValueKey(key));

  testWidgets('a key is renamed, and its passphrase forgotten, changed and removed', (tester) async {
    final vault = await openVault(tester);
    final id = (await protectedKey(tester, vault, save: true)).id;
    KeyEntry key() => vault.entry<KeyEntry>(id)!;
    await tester.pumpWidget(screen('en', ThemeMode.light, KeysPage(vault: vault)));
    await tester.tap(byKey('openKey-Work'));
    await tester.pumpAndSettle();
    expect(find.text('ecdsa-sha2-nistp256 256'), findsOneWidget);
    expect(find.text('me@work'), findsOneWidget);

    await tester.tap(byKey('passphraseSaved'));
    await waitFor(tester, () => key().passphrase == null);
    expect(readKey(key().privateKey!), isNull, reason: 'the key stays protected');

    final next = testSecret();
    await tester.tap(byKey('changePassphrase'));
    await tester.pumpAndSettle();
    await tester.enterText(byKey('nextPassphrase'), next);
    await tester.enterText(byKey('repeatPassphrase'), 'something else');
    await tester.tap(byKey('savePassphraseChange'));
    await tester.pumpAndSettle();
    expect(find.text('The passphrases do not match.'), findsOneWidget);
    await tester.enterText(byKey('repeatPassphrase'), next);
    await tester.tap(byKey('savePassphraseChange'));
    await waitFor(tester, () => byKey('savePassphraseChange').evaluate().isEmpty);
    expect(readKey(key().privateKey!, passphrase: next)!.fingerprint, key().fingerprint);
    expect(key().passphrase == null, isTrue, reason: 'it was not saved before either');

    await tester.tap(byKey('changePassphrase'));
    await tester.pumpAndSettle();
    await tester.runAsync(() => vault.put(KeyEntry.fromJson(id, {...key().dataJson(), 'name': 'Named elsewhere'})));
    await tester.tap(byKey('removePassphrase'));
    await waitFor(tester, () => byKey('removePassphrase').evaluate().isEmpty);
    expect(key().name, 'Named elsewhere');
    expect(readKey(key().privateKey!)!.fingerprint, key().fingerprint);

    await tester.enterText(byKey('renameKey'), 'Work laptop');
    await tester.tap(byKey('saveKeyName'));
    await waitFor(tester, () => byKey('saveKeyName').evaluate().isEmpty);
    expect(key().name, 'Work laptop');
  });

  testWidgets('a passphrase that is not saved is asked for once per unlock', (tester) async {
    final vault = await openVault(tester);
    final key = await protectedKey(tester, vault, save: false);
    final host = HostEntry(id: 'h', name: 'web', host: 'web', username: 'u', auth: HostAuth.key, keyId: key.id);
    await tester.runAsync(() async {
      await vault.put(host);
      vault.lock();
      await vault.unlock(masterPassword);
    });
    ConnectionTarget? target;
    await tester.pumpWidget(
      screen(
        'en',
        ThemeMode.light,
        Builder(
          builder: (context) => TextButton(
            onPressed: () async => target = await connectionTargetFor(context, vault, host),
            child: const Text('connect'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('connect'));
    await tester.pumpAndSettle();
    await tester.enterText(byKey('askKeyPassphrase'), 'wrong');
    await tester.tap(byKey('useKeyPassphrase'));
    await waitFor(tester, () => find.text('The passphrase does not open this key.').evaluate().isNotEmpty);
    await tester.enterText(byKey('askKeyPassphrase'), passphrase);
    await tester.tap(byKey('useKeyPassphrase'));
    await waitFor(tester, () => target != null);
    expect(target!.passphrase == passphrase, isTrue);

    target = null;
    await tester.tap(find.text('connect'));
    await tester.pumpAndSettle();
    expect(byKey('askKeyPassphrase'), findsNothing);
    expect(target!.passphrase == passphrase, isTrue);

    await tester.runAsync(() async {
      vault.lock();
      await vault.unlock(masterPassword);
    });
    await tester.tap(find.text('connect'));
    await tester.pumpAndSettle();
    expect(byKey('askKeyPassphrase'), findsOneWidget, reason: 'locking forgets it');
  });

  testWidgets('a passphrase whose check ends after the vault locked is not kept for the next unlock', (tester) async {
    final vault = await openVault(tester);
    final key = await protectedKey(tester, vault, save: false);
    await tester.runAsync(() async {
      vault.lock();
      await vault.unlock(masterPassword);
    });
    String? answer;
    await tester.pumpWidget(
      screen(
        'en',
        ThemeMode.light,
        Builder(
          builder: (context) => TextButton(
            onPressed: () async => answer = await askKeyPassphrase(context, vault, key),
            child: const Text('ask'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('ask'));
    await tester.pumpAndSettle();
    await tester.enterText(byKey('askKeyPassphrase'), passphrase);
    await tester.tap(byKey('useKeyPassphrase'));
    vault.lock();
    await waitFor(tester, () => answer != null);
    await tester.runAsync(() => vault.unlock(masterPassword));
    expect(knownKeyPassphrase(vault, key) == null, isTrue);
  });

  Future<KeyEntry> replacedElsewhere(WidgetTester tester, PersonalVault vault, KeyEntry key) async =>
      (await tester.runAsync(() async {
        final other = testSecret();
        final replacement = await newKeyEntry(
          vault,
          name: key.name,
          pem: await generateKey(KeyKind.ecdsa256, vault.crypto.sodium, 'rotated', passphrase: other),
          passphrase: other,
          savePassphrase: false,
          id: key.id,
        );
        await vault.put(replacement);
        return replacement;
      }))!;

  testWidgets('a remembered passphrase is not used for the key that replaced it on another device', (tester) async {
    final vault = await openVault(tester);
    final key = await protectedKey(tester, vault, save: false);
    expect(knownKeyPassphrase(vault, key) == passphrase, isTrue);
    final replacement = await replacedElsewhere(tester, vault, key);
    expect(knownKeyPassphrase(vault, replacement) == null, isTrue);
  });

  testWidgets('a key that is replaced on another device while its passphrase is typed stays as replaced', (
    tester,
  ) async {
    final vault = await openVault(tester);
    final key = await protectedKey(tester, vault, save: false);
    await tester.pumpWidget(screen('en', ThemeMode.light, KeysPage(vault: vault)));
    await tester.tap(byKey('openKey-Work'));
    await tester.pumpAndSettle();

    await tester.tap(byKey('changePassphrase'));
    await tester.pumpAndSettle();
    final second = await replacedElsewhere(tester, vault, key);
    final next = testSecret();
    await tester.enterText(byKey('nextPassphrase'), next);
    await tester.enterText(byKey('repeatPassphrase'), next);
    await tester.tap(byKey('savePassphraseChange'));
    await waitFor(tester, () => byKey('savePassphraseChange').evaluate().isEmpty);
    expect(vault.keys.single.privateKey == second.privateKey, isTrue);
    expect(find.text('\u2068Work\u2069 was replaced.'), findsOneWidget);

    await tester.runAsync(() async {
      await vault.put(key);
      vault.lock();
      await vault.unlock(masterPassword);
    });
    await tester.pumpAndSettle();
    await tester.tap(byKey('passphraseSaved'));
    await tester.pumpAndSettle();
    await replacedElsewhere(tester, vault, key);
    await tester.enterText(byKey('askKeyPassphrase'), passphrase);
    await tester.tap(byKey('useKeyPassphrase'));
    await waitFor(tester, () => byKey('useKeyPassphrase').evaluate().isEmpty);
    expect(vault.keys.single.passphrase == null, isTrue, reason: 'it does not open the new key');
  });

  testWidgets('a certificate of a key that is replaced on another device meanwhile is not given to the new key', (
    tester,
  ) async {
    final vault = await openVault(tester);
    final key = (await tester.runAsync(
      () async => addKey(vault, name: 'Work', pem: await generateKey(KeyKind.ed25519, vault.crypto.sodium, 'me@work')),
    ))!;
    await tester.pumpWidget(screen('en', ThemeMode.light, KeysPage(vault: vault)));
    await tester.tap(byKey('keyMenu-Work'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('addCertificate'));
    await tester.pumpAndSettle();
    await tester.enterText(byKey('certificateText'), certificateFor(key.publicKey!));
    await replacedElsewhere(tester, vault, key);
    await tester.tap(byKey('saveCertificate'));
    await tester.pumpAndSettle();
    expect(vault.keys.single.certificate, isNull);
    expect(find.text('This certificate is for a different key.'), findsOneWidget);
  });

  testWidgets('a key is replaced in place: its users keep it, and nothing of the old one stays', (tester) async {
    final vault = await openVault(tester);
    final old = await protectedKey(tester, vault, save: false);
    final users = [
      IdentityEntry(id: 'i', name: 'Deploy', username: 'deploy', keyId: old.id),
      GroupEntry(id: 'g', name: 'Production', keyId: old.id),
      HostEntry(id: 'h', name: 'web-01', host: 'web', username: 'ops', auth: HostAuth.key, keyId: old.id),
    ];
    await tester.runAsync(
      () => vault.putAll([
        ...users,
        old.changedBy({'certificate': certificateFor(old.publicKey!)}),
      ]),
    );
    KeyPassphrases.of(vault).remember(old.privateKey!, passphrase);
    final next = (await tester.runAsync(() => generateKey(KeyKind.ed25519, vault.crypto.sodium, 'rotated')))!;

    await tester.pumpWidget(
      screen('en', ThemeMode.light, KeysPage(vault: vault, files: PickOne('id_new', utf8.encode(next)))),
    );
    await tester.tap(byKey('keyMenu-Work'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('replaceKey'));
    await tester.pumpAndSettle();
    for (final name in ['web-01', 'Production', 'Deploy']) {
      expect(find.textContaining(name, findRichText: true), findsOneWidget);
    }
    await tester.tap(byKey('keyFromFile'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('saveKey'));
    await waitFor(tester, () => find.text('\u2068Work\u2069 was replaced.').evaluate().isNotEmpty);

    final key = vault.keys.single;
    expect((key.id, key.name, key.fingerprint), (old.id, 'Work', readKey(next)!.fingerprint));
    expect((key.certificate, key.passphrase), (null, null));
    expect(knownKeyPassphrase(vault, key), '', reason: 'the remembered passphrase was for the old key');
    expect(
      [for (final user in users) vault.entry<VaultEntry>(user.id)!.dataJson()],
      [for (final user in users) user.dataJson()],
    );
  });

  testWidgets('a key that was replaced or deleted on another device is not replaced by the older choice', (
    tester,
  ) async {
    final vault = await openVault(tester);
    final old = await protectedKey(tester, vault, save: true);
    final next = (await tester.runAsync(() => generateKey(KeyKind.ed25519, vault.crypto.sodium, 'rotated')))!;
    await tester.pumpWidget(
      screen('en', ThemeMode.light, KeysPage(vault: vault, files: PickOne('id_new', utf8.encode(next)))),
    );
    await tester.tap(byKey('keyMenu-Work'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('replaceKey'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('keyFromFile'));
    await tester.pumpAndSettle();
    final elsewhere = await replacedElsewhere(tester, vault, old);
    final refused = find.textContaining('replaced or deleted on another device');
    await tester.tap(byKey('saveKey'));
    await waitFor(tester, () => refused.evaluate().isNotEmpty);
    expect(vault.keys.single.fingerprint, elsewhere.fingerprint);

    await tester.runAsync(() => vault.delete(old.id));
    await tester.enterText(byKey('keyPem'), next);
    await tester.pump();
    expect(refused, findsNothing);
    await tester.tap(byKey('saveKey'));
    await waitFor(tester, () => refused.evaluate().isNotEmpty);
    expect(vault.keys, isEmpty);
    expect(byKey('saveKey'), findsOneWidget);
  });

  testWidgets('a certificate is removed from the key it was shown for, not from the one that replaced it', (
    tester,
  ) async {
    final vault = await openVault(tester);
    final old = await protectedKey(tester, vault, save: true);
    await tester.runAsync(() => vault.put(old.changedBy({'certificate': certificateFor(old.publicKey!)})));
    await tester.pumpWidget(screen('en', ThemeMode.light, KeysPage(vault: vault)));
    await tester.tap(byKey('keyMenu-Work'));
    await tester.pumpAndSettle();
    final elsewhere = await replacedElsewhere(tester, vault, old);
    await tester.tap(byKey('removeCertificate'));
    await tester.pumpAndSettle();
    expect(vault.keys.single.fingerprint, elsewhere.fingerprint);
  });

  testWidgets('a key that could not be written says so, and does not say that it was replaced', (tester) async {
    final vault = await openVault(tester);
    final old = await protectedKey(tester, vault, save: true);
    final next = (await tester.runAsync(() => generateKey(KeyKind.ed25519, vault.crypto.sodium, 'rotated')))!;
    await tester.pumpWidget(
      screen('en', ThemeMode.light, KeysPage(vault: vault, files: PickOne('id_new', utf8.encode(next)))),
    );
    await tester.tap(byKey('keyMenu-Work'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('replaceKey'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('keyFromFile'));
    await tester.pumpAndSettle();
    dir.deleteSync(recursive: true);
    final inTheWay = File(dir.path)..createSync();
    await tester.tap(byKey('saveKey'));
    await waitFor(tester, () => find.textContaining('Check that there is free space').evaluate().isNotEmpty);
    expect(byKey('saveKey'), findsOneWidget);
    expect(find.textContaining('was replaced'), findsNothing);
    expect(vault.keys.single.fingerprint, old.fingerprint);

    inTheWay.deleteSync();
    await tester.tap(byKey('saveKey'));
    await waitFor(tester, () => find.textContaining('was replaced').evaluate().isNotEmpty);
    expect(vault.keys.single.fingerprint, readKey(next)!.fingerprint);
  });

  testWidgets('a key that was made but could not be written says so, and is made again', (tester) async {
    final vault = await openVault(tester);
    await tester.pumpWidget(screen('en', ThemeMode.light, KeysPage(vault: vault)));
    await tester.tap(byKey('addKey'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('generateKey'));
    await tester.pumpAndSettle();
    await tester.enterText(byKey('keyName'), 'Laptop');
    dir.deleteSync(recursive: true);
    final inTheWay = File(dir.path)..createSync();
    await tester.tap(byKey('generate'));
    await waitFor(tester, () => find.textContaining('Check that there is free space').evaluate().isNotEmpty);
    expect(vault.keys, isEmpty);

    inTheWay.deleteSync();
    await tester.tap(byKey('generate'));
    await waitFor(tester, () => byKey('generate').evaluate().isEmpty);
    expect(vault.keys.single.name, 'Laptop');
  });

  testWidgets('a certificate file that is not text says so', (tester) async {
    final vault = await openVault(tester);
    await protectedKey(tester, vault, save: true);
    await tester.pumpWidget(
      screen('en', ThemeMode.light, KeysPage(vault: vault, files: PickOne('photo.jpg', [0xff, 0xd8, 0xff, 0xe0]))),
    );
    await tester.tap(byKey('keyMenu-Work'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('addCertificate'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('certificateFromFile'));
    await tester.pumpAndSettle();
    expect(find.textContaining('photo.jpg'), findsOneWidget);
  });

  testWidgets('deleting a key names who uses it, and is undone', (tester) async {
    final vault = await openVault(tester);
    final key = await protectedKey(tester, vault, save: true);
    await tester.runAsync(() async {
      await vault.put(IdentityEntry(id: 'i', name: 'Deploy', username: 'deploy', keyId: key.id));
      await vault.put(GroupEntry(id: 'g', name: 'Production', keyId: key.id));
      await vault.put(
        const HostEntry(id: 'h', name: 'web-01', host: 'web', username: '', identityId: 'i', group: 'Production'),
      );
    });
    await tester.pumpWidget(screen('en', ThemeMode.light, KeysPage(vault: vault)));
    await tester.tap(byKey('keyMenu-Work'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('deleteKey'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Production', findRichText: true), findsOneWidget);
    expect(find.textContaining('Deploy', findRichText: true), findsOneWidget);
    await tester.tap(byKey('deleteUsed'));
    await waitFor(tester, () => find.text('Undo').evaluate().isNotEmpty);
    expect(vault.keys, isEmpty);
    await tester.tap(find.text('Undo'));
    await waitFor(tester, () => vault.keys.isNotEmpty);
    expect(vault.keys.single.id, key.id);

    await tester.pumpWidget(screen('en', ThemeMode.light, IdentitiesPage(vault: vault)));
    await tester.pumpAndSettle();
    await tester.tap(byKey('identityMenu-Deploy'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('deleteIdentity'));
    await tester.pumpAndSettle();
    expect(find.textContaining('web-01', findRichText: true), findsOneWidget);
    await tester.tap(byKey('deleteUsed'));
    await waitFor(tester, () => find.text('Undo').evaluate().isNotEmpty);
    expect(vault.identities, isEmpty);
    await tester.tap(find.text('Undo'));
    await waitFor(tester, () => vault.identities.isNotEmpty);
  });

  testWidgets('what cannot be imported says why, and the clipboard fills the key', (tester) async {
    final vault = await openVault(tester);
    final pem = await generateKey(KeyKind.ed25519, vault.crypto.sodium, 'x');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => call.method == 'Clipboard.getData' ? {'text': pem} : null,
    );
    Future<void> open(LocalFiles files) async {
      await tester.pumpWidget(screen('en', ThemeMode.light, KeysPage(key: UniqueKey(), vault: vault, files: files)));
      await tester.tap(byKey('addKey'));
      await tester.pumpAndSettle();
      await tester.tap(byKey('importKey'));
      await tester.pumpAndSettle();
      await tester.tap(byKey('keyFromFile'));
      await waitFor(tester, () => byKey('dialogProblem').evaluate().isNotEmpty);
    }

    await open(PickOne('photo.jpg', [0xff, 0xd8, 0xff, 0xe0, 0]));
    expect(find.textContaining('photo.jpg could not be read'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await open(PickOne('id_ed25519.pub', utf8.encode(readKey(pem)!.publicKey)));
    expect(find.textContaining('public half'), findsOneWidget);

    await tester.tap(byKey('keyFromClipboard'));
    await tester.pumpAndSettle();
    expect(byKey('dialogProblem'), findsNothing);
    await tester.tap(byKey('saveKey'));
    await waitFor(tester, () => vault.keys.isNotEmpty);
    expect(vault.keys.single.fingerprint, readKey(pem)!.fingerprint);
  });

  final env = Platform.environment;
  for (final inHardware in [false, true]) {
    testWidgets(
      'a key ${inHardware ? 'of this device ' : ''}is installed on a server, checked, and chosen for the host',
      skip: env['TILDECK_TEST_SSH_HOST'] == null,
      (tester) async {
        final vault = await openVault(tester);
        final chips = FakeChips();
        final password = env['TILDECK_TEST_SSH_PASSWORD'];
        final host = HostEntry(
          id: 'h',
          name: 'test server',
          host: env['TILDECK_TEST_SSH_HOST']!,
          port: int.parse(env['TILDECK_TEST_SSH_PORT'] ?? '2222'),
          username: env['TILDECK_TEST_SSH_USER'] ?? 'tildeck',
          password: password,
        );
        await tester.runAsync(() async {
          await vault.put(host);
          if (inHardware) {
            final keys = DeviceKeys.attach(vault, chips, DeviceSettingsStore());
            addTearDown(keys.detach);
            await keys.create('New');
          } else {
            await addKey(vault, name: 'New', pem: await generateKey(KeyKind.ed25519, vault.crypto.sodium, 'new'));
          }
        });
        final connector = SshConnector(knownHosts: MemoryKnownHosts());
        Future<bool> trust({
          required ConnectionTarget target,
          required KnownHost presented,
          required HostKeyStatus status,
          KnownHost? previous,
        }) async => true;
        await tester.pumpWidget(
          screen(
            'en',
            ThemeMode.light,
            KeysPage(
              vault: vault,
              connect: (context, place) async => connector.connect(
                (await connectionTargetFor(context, place.vault, place.host))!,
                promptHostKey: trust,
              ),
              check: (context, place) async => connector.acceptsKey(
                (await connectionTargetFor(context, place.vault, place.host))!,
                promptHostKey: trust,
              ),
            ),
          ),
        );
        if (inHardware) await waitFor(tester, () => find.text('Stays on this device').evaluate().isNotEmpty);
        await tester.tap(byKey('keyMenu-New'));
        await tester.pumpAndSettle();
        await tester.tap(byKey('installKey'));
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          await tester.tap(byKey('installKeyButton'));
          for (var i = 0; i < 300 && byKey('installWorks').evaluate().isEmpty; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
            await tester.pump();
          }
        });
        expect(byKey('installWorks'), findsOneWidget);
        expect(chips.prompts, isEmpty);
        await tester.tap(byKey('useInstalledKey'));
        await waitFor(tester, () => vault.hosts.single.auth == HostAuth.key);
        expect(vault.hosts.single.keyId, vault.keys.single.id);
        expect(vault.hosts.single.password == password, isTrue, reason: 'the password stays for going back');
      },
    );
  }
}
