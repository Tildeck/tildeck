import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/app.dart';
import 'package:tildeck/cloud/cloud_refresher.dart';
import 'package:tildeck/server_check.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/sync/account_service.dart';
import 'package:tildeck/sync/recovery_key.dart';
import 'package:tildeck/sync/sync_engine.dart';
import 'package:tildeck/sync/sync_server.dart';
import 'package:tildeck/ui/vault_screen.dart';
import 'package:tildeck/vault/backup.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/password_rules.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'connect_support.dart';
import 'fake_clouds.dart';
import 'fake_sync_server.dart';
import 'test_secrets.dart';

final password = testSecret();
final newPassword = testSecret();
final thirdPassword = testSecret();
final oldToken = testSecret();

void main() {
  late Directory dir;
  late FakeSyncServer server;
  final shownVaults = <PersonalVault>{};

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('tildeck-sync-ui');
    server = FakeSyncServer();
  });
  tearDown(() => dir.delete(recursive: true));

  Widget app(PersonalVault vault) {
    shownVaults.add(vault);
    return TildeckApp(
      key: ObjectKey(vault),
      vault: vault,
      commonPasswords: CommonPasswords({'1q2w3e4r5t6y'}),
      checker: ServerChecker(client: server.client),
      syncClient: server.client,
      connector: SshConnector(knownHosts: MemoryKnownHosts()),
      showKeyBar: false,
    );
  }

  /// Real work (Argon2id in an isolate, file writes) completes outside the
  /// test's fake clock; let it run between frames until [done].
  Future<void> waitFor(WidgetTester tester, bool Function() done, String what) async {
    for (var i = 0; i < 1000; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      // Advances the test clock too, so route transitions finish.
      await tester.pump(const Duration(milliseconds: 20));
      if (done()) return;
    }
    final error = find.byKey(const ValueKey('syncError')).evaluate().isNotEmpty
        ? find.byKey(const ValueKey('syncError'))
        : find.byKey(const ValueKey('passwordError'));
    fail(
      'timed out waiting for $what${error.evaluate().isEmpty ? '' : ': ${tester.widget<ErrorLine>(error).message}'}',
    );
  }

  void testVaults(String description, WidgetTesterCallback body) => testWidgets(description, (tester) async {
    shownVaults.clear();
    await body(tester);
    await tester.pumpWidget(const SizedBox());
    var written = false;
    unawaited(Future.wait([for (final vault in shownVaults) vault.flush()]).then((_) => written = true));
    await waitFor(tester, () => written, 'the vaults to be written');
  });

  bool shown(Finder f) => f.evaluate().isNotEmpty;

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.ensureVisible(find.byKey(ValueKey(key)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey(key)));
  }

  Future<void> fillAccountForm(WidgetTester tester, String choice) async {
    await chooseOnServer(tester, choice);
    await tester.enterText(find.byKey(const ValueKey('syncEmail')), 'user@example.test');
    await tester.enterText(find.byKey(const ValueKey('syncPassword')), password);
  }

  Map<String, dynamic> waitingDevice() => server.devices.values.singleWhere((d) => d['status'] == 'pending');

  testVaults('register on one device, sign in on another, and the vault arrives once approved', (tester) async {
    // Tall enough that every screen of the flow is built whole.
    tester.view.physicalSize = const Size(560, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // The first device has a vault with a host, and no account yet.
    final a = (await tester.runAsync(() async {
      final v = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/a.json'));
      await v.load();
      await v.create(password);
      await v.put(HostEntry(id: v.newId(), name: 'Database', host: 'db.example.com', username: 'ops'));
      return v;
    }))!;
    server.registration = 'invite';
    await tester.pumpWidget(app(a));
    await waitFor(tester, () => shown(find.byKey(const ValueKey('openSync'))), 'the main screen');
    await tester.tap(find.byKey(const ValueKey('openSync')));
    await tester.pumpAndSettle();

    await fillAccountForm(tester, 'chooseCreate');
    final invite = testSecret();
    await tester.enterText(find.byKey(const ValueKey('syncInvite')), ' $invite ');
    await tester.enterText(find.byKey(const ValueKey('syncPassword')), 'not-the-master-password');
    await tap(tester, 'createContinue');
    await waitFor(tester, () => shown(find.byKey(const ValueKey('syncError'))), 'the error');
    expect(find.text("That is not this vault's master password."), findsOneWidget);
    expect(server.account == null, isTrue, reason: 'no account yet');

    await tester.enterText(find.byKey(const ValueKey('syncPassword')), password);
    await tap(tester, 'createContinue');
    await waitFor(tester, () => shown(find.byKey(const ValueKey('recoveryKey'))), 'the recovery key');

    // The recovery key is shown once, is a valid key, and must be confirmed.
    final written = tester.widget<SelectableText>(find.byKey(const ValueKey('recoveryKey'))).data!;
    expect(RecoveryKeyCodec(await tester.runAsync(VaultCrypto.load) as VaultCrypto).decode(written), isNotNull);
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('recoveryContinue'))).onPressed, isNull);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(server.account == null, isTrue);
    expect(find.byKey(const ValueKey('recoveryKey')), findsNothing);
    await tap(tester, 'createContinue');
    await waitFor(tester, () => shown(find.byKey(const ValueKey('recoveryKey'))), 'a recovery key');
    await tap(tester, 'recoverySaved');
    await tester.pump();
    await tap(tester, 'recoveryContinue');
    await waitFor(tester, () => server.records.isNotEmpty && a.dirtyRecords.isEmpty, 'the first upload');
    await tester.pump();
    expect(find.text('Signed in as user@example.test'), findsOneWidget);
    expect(
      (server.account!['auth_key'] as String).contains(password),
      isFalse,
      reason: 'the auth key is not the password',
    );
    expect(server.account!['invite_code'] == invite, isTrue, reason: 'the invite code, without its spaces');

    // The second device has no vault: it signs in and waits for approval.
    final b = (await tester.runAsync(() async {
      final v = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/b.json'));
      await v.load();
      return v;
    }))!;
    await tester.pumpWidget(app(b));
    await waitFor(tester, () => shown(find.byKey(const ValueKey('connectServer'))), 'the create screen');
    await tap(tester, 'connectServer');
    await tester.pumpAndSettle();
    await fillAccountForm(tester, 'chooseSignIn');
    await tap(tester, 'syncSignIn');
    await waitFor(tester, () => shown(find.text('This device waits for approval')), 'the approval screen');
    expect(b.status, VaultStatus.missing, reason: 'a pending device gets no vault');

    // Still waiting after a check; then approved from the first device.
    await tester.pump(const Duration(seconds: 5));
    await waitFor(tester, () => true, 'a check');
    expect(b.status, VaultStatus.missing);
    waitingDevice()['status'] = 'active';
    await tester.pump(const Duration(seconds: 5));
    await waitFor(tester, () => b.status == VaultStatus.unlocked && b.hosts.isNotEmpty, 'the vault');
    await waitFor(tester, () => shown(find.text('Database')), 'the hosts list');
    expect(b.vaultId, a.vaultId);
  });

  testVaults('a removed device signs in again as a new one and syncs once approved', (tester) async {
    tester.view.physicalSize = const Size(560, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final vault = (await tester.runAsync(() async {
      final v = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/a.json'));
      await v.load();
      await v.create(password);
      final keys = (await v.passwordKeys(password))!;
      server.account = {
        'email': 'user@example.test',
        'auth_key': base64.encode(keys.authKey.extractBytes()),
        'vault_id': v.vaultId,
        'kdf': {'alg': 'argon2id13', 'ops': v.kdf.opsLimit, 'mem': v.kdf.memLimit, 'salt': base64.encode(v.kdf.salt)},
        'wrap_pw': {'nonce': base64.encode(v.wrapPw.nonce), 'ct': base64.encode(v.wrapPw.ciphertext)},
      };
      keys.dispose();
      await v.setAccount(
        SyncAccount(
          server: 'https://sync.example.test',
          email: 'user@example.test',
          deviceId: 'old-id',
          deviceName: 'Office PC',
          token: oldToken,
        ),
      );
      return v;
    }))!;
    server.devices['old-id'] = {'id': 'old-id', 'name': 'Office PC', 'status': 'revoked', 'token': oldToken};

    await tester.pumpWidget(app(vault));
    await waitFor(tester, () => shown(find.byKey(const ValueKey('openSync'))), 'the main screen');
    await tester.tap(find.byKey(const ValueKey('openSync')));
    await waitFor(tester, () => shown(find.byKey(const ValueKey('syncNow'))), 'the sync screen');
    await tap(tester, 'syncNow');
    await waitFor(tester, () => shown(find.byKey(const ValueKey('signInAgain'))), 'the signed-out state');
    expect(find.text('This device was signed out of the account. Sign in again to keep syncing.'), findsOneWidget);

    await tap(tester, 'signInAgain');
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('signInAgainPassword')), password);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await waitFor(tester, () => shown(find.text('This device waits for approval')), 'the approval screen');
    final waiting = server.devices.values.where((d) => d['status'] == 'pending').toList();
    // The devices' names and states, never their tokens.
    expect(waiting.length, 1, reason: '${[for (final d in server.devices.values) (d['name'], d['status'])]}');
    final fresh = waiting.single;
    expect(fresh['id'], isNot('old-id'), reason: 'a removed device comes back as a new one');

    fresh['status'] = 'active';
    await tester.pump(const Duration(seconds: 5));
    await waitFor(
      tester,
      () => vault.account?.deviceId == fresh['id'] && shown(find.byKey(const ValueKey('syncNow'))),
      'the new sign-in',
    );
    // Approval alone starts a sync; nobody presses "Sync now".
    await waitFor(tester, () => shown(find.text('Synced just now')), 'a sync');
  });

  testVaults('a forgotten master password is reset with the recovery key, then changed again', (tester) async {
    tester.view.physicalSize = const Size(560, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final vault = (await tester.runAsync(() async {
      final v = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/a.json'));
      await v.load();
      await v.create(password);
      await v.put(HostEntry(id: v.newId(), name: 'Database', host: 'db.example.com', username: 'ops'));
      return v;
    }))!;
    final engine = SyncEngine(
      vault: vault,
      serverFor: (a) => SyncServer(a, client: server.client),
      changeDelay: const Duration(days: 1),
      activeInterval: const Duration(days: 1),
      interval: const Duration(days: 1),
    );
    final recoveryKey = (await tester.runAsync(() async {
      final accounts = AccountService(vault: vault, engine: engine);
      final key = await accounts.newRecoveryKey(password);
      await accounts.register(
        address: 'https://sync.example.test',
        email: 'user@example.test',
        password: password,
        recoveryKey: key,
        locale: 'en',
        deviceName: 'Office PC',
      );
      return key;
    }))!;
    engine.dispose();
    vault.lock();

    await tester.pumpWidget(app(vault));
    await waitFor(tester, () => shown(find.byKey(const ValueKey('forgotPassword'))), 'the unlock screen');
    await tap(tester, 'forgotPassword');
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('recoverAddress')), 'https://sync.example.test');
    await tester.enterText(find.byKey(const ValueKey('recoverEmail')), 'user@example.test');
    await tester.enterText(find.byKey(const ValueKey('recoverKey')), recoveryKey);
    await tester.enterText(find.byKey(const ValueKey('newPassword')), newPassword);
    await tester.enterText(find.byKey(const ValueKey('newPasswordConfirm')), newPassword);
    await tap(tester, 'recover');
    await waitFor(tester, () => vault.status == VaultStatus.unlocked && shown(find.text('Database')), 'the vault');
    await waitFor(tester, () => shown(find.byIcon(Icons.cloud_done_outlined)), 'the sync');

    // And changed once more, from the key button.
    await tap(tester, 'placeSettings');
    await tester.pumpAndSettle();
    await tap(tester, 'settings-password');
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('currentPassword')), newPassword);
    await tester.enterText(find.byKey(const ValueKey('newPassword')), thirdPassword);
    await tester.enterText(find.byKey(const ValueKey('newPasswordConfirm')), thirdPassword);
    await tap(tester, 'changePassword');
    await waitFor(
      tester,
      () => server.passwordChanges == 1 && !shown(find.byKey(const ValueKey('changePassword'))),
      'the change',
    );
    final reopened = (await tester.runAsync(() async {
      final v = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/a.json'));
      await v.load();
      return v.unlock(thirdPassword);
    }))!;
    expect(reopened, isTrue);
  });

  testVaults('a signed-in device approves a waiting one', (tester) async {
    tester.view.physicalSize = const Size(560, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final vault = (await tester.runAsync(() async {
      final v = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/a.json'));
      await v.load();
      await v.create(password);
      return v;
    }))!;
    server.account = {'email': 'user@example.test'};
    final me = server.devices['me'] = {'id': 'me', 'name': 'Office PC', 'status': 'active', 'token': server.tokenA};
    server.devices['phone'] = {'id': 'phone', 'name': 'Phone', 'status': 'pending', 'token': testSecret()};
    await tester.runAsync(
      () => vault.setAccount(
        SyncAccount(
          server: 'https://sync.example.test',
          email: 'user@example.test',
          deviceId: me['id']!,
          deviceName: 'Office PC',
          token: server.tokenA,
        ),
      ),
    );
    await tester.pumpWidget(app(vault));
    await waitFor(tester, () => shown(find.byKey(const ValueKey('openSync'))), 'the main screen');
    await tester.tap(find.byKey(const ValueKey('openSync')));
    await waitFor(tester, () => shown(find.byKey(const ValueKey('approve-phone'))), 'the waiting device');
    expect(find.text('This device'), findsOneWidget);
    expect(find.text('Waiting for approval'), findsOneWidget);

    await tester.pumpAndSettle();
    final wrong = '${(int.parse(server.approvalCode) + 1) % 1000000}'.padLeft(6, '0');
    for (final typed in [wrong, server.approvalCode]) {
      await tester.tap(find.byKey(const ValueKey('approve-phone')));
      await tester.pumpAndSettle();
      expect(find.text('Approve \u2068Phone\u2069?'), findsOneWidget);
      expect(find.textContaining(server.approvalCode), findsNothing);
      await tester.enterText(find.byKey(const ValueKey('totpCode')), typed);
      await tester.tap(find.byKey(const ValueKey('totpCodeContinue')));
      if (typed == wrong) {
        await waitFor(tester, () => shown(find.textContaining('That code is not right')), 'the refusal');
        expect(server.devices['phone']!['status'], 'pending');
        await tester.pumpAndSettle();
      }
    }
    await waitFor(tester, () => !shown(find.byKey(const ValueKey('approve-phone'))), 'the approval');
    expect(server.devices['phone']!['status'], 'active');
  });

  Future<(PersonalVault, String?)> vaultWith(
    WidgetTester tester,
    String name,
    String host, {
    required String secret,
    bool registered = false,
  }) async => (await tester.runAsync(() async {
    final v = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/$name.json'));
    await v.load();
    await v.create(secret);
    await v.put(HostEntry(id: v.newId(), name: host, host: '$name.example.com', username: 'ops'));
    if (!registered) return (v, null);
    final engine = SyncEngine(
      vault: v,
      serverFor: (a) => SyncServer(a, client: server.client),
    );
    final accounts = AccountService(vault: v, engine: engine);
    final key = await accounts.newRecoveryKey(secret);
    await accounts.register(
      address: 'https://sync.example.test',
      email: 'user@example.test',
      password: secret,
      recoveryKey: key,
      locale: 'en',
      deviceName: 'Office PC',
    );
    await engine.sync();
    engine.dispose();
    return (v, key);
  }))!;

  Future<void> signInToTheOtherVault(WidgetTester tester, PersonalVault mine) async {
    await tester.pumpWidget(app(mine));
    await waitFor(tester, () => shown(find.byKey(const ValueKey('openSync'))), 'the main screen');
    await tester.tap(find.byKey(const ValueKey('openSync')));
    await tester.pumpAndSettle();
    await fillAccountForm(tester, 'chooseSignIn');
    await tap(tester, 'syncSignIn');
    await waitFor(tester, () => shown(find.text('This device waits for approval')), 'the approval screen');
    waitingDevice()['status'] = 'active';
    await tester.pump(const Duration(seconds: 5));
    await waitFor(tester, () => shown(find.byKey(const ValueKey('otherVaultBring'))), 'the choice');
  }

  void tall(WidgetTester tester) {
    tester.view.physicalSize = const Size(560, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  testVaults("the account's password is asked, not this device's, and a refusal says that they can differ", (
    tester,
  ) async {
    tall(tester);
    await vaultWith(tester, 'a', 'Database', secret: password, registered: true);
    final (mine, _) = await vaultWith(tester, 'b', 'Backup box', secret: newPassword);
    await tester.pumpWidget(app(mine));
    await waitFor(tester, () => shown(find.byKey(const ValueKey('openSync'))), 'the main screen');
    await tap(tester, 'openSync');
    await tester.pumpAndSettle();
    await fillAccountForm(tester, 'chooseSignIn');
    await tester.enterText(find.byKey(const ValueKey('syncPassword')), newPassword);
    await tap(tester, 'syncSignIn');
    await waitFor(tester, () => shown(find.byKey(const ValueKey('syncError'))), 'the refusal');
    expect(
      tester.widget<ErrorLine>(find.byKey(const ValueKey('syncError'))).message,
      contains('can be different from the one that opens'),
    );
  });

  testVaults("signing in with another vault on the device: its entries can join the account's", (tester) async {
    tall(tester);
    final (account, _) = await vaultWith(tester, 'a', 'Database', secret: password, registered: true);
    final (mine, _) = await vaultWith(tester, 'b', 'Backup box', secret: newPassword);
    final ownId = mine.vaultId;
    await signInToTheOtherVault(tester, mine);
    expect((mine.vaultId, mine.account), (ownId, null), reason: 'nothing changed yet');

    await tap(tester, 'otherVaultBring');
    await waitFor(tester, () => shown(find.text('Signed in as user@example.test')), 'the account');
    expect(mine.vaultId, account.vaultId);
    expect(mine.hosts.map((h) => h.name), ['Backup box', 'Database']);
    await waitFor(tester, () => mine.waitingChanges == 0, 'the upload');
    expect(shown(find.textContaining('restored from a backup')), isFalse);
  });

  testVaults('entries that cannot be read stop joining, and the message says how to bring the rest', (tester) async {
    tall(tester);
    final (account, _) = await vaultWith(tester, 'a', 'Database', secret: password, registered: true);
    final (mine, _) = await vaultWith(tester, 'b', 'Backup box', secret: newPassword);
    final ownId = mine.vaultId;
    final shared = account.hosts.single;
    await tester.runAsync(() async {
      await mine.put(shared.copyWith(name: 'Database, edited here'));
      final file = File('${dir.path}/b.json');
      final j = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      final sound = (j['records'] as List).first as Map<String, dynamic>;
      (j['records'] as List).add({...sound, 'id': mine.newId()});
      file.writeAsStringSync(jsonEncode(j));
      mine.lock();
      await mine.load();
      await mine.unlock(newPassword);
    });
    await signInToTheOtherVault(tester, mine);
    await tap(tester, 'otherVaultBring');
    await waitFor(tester, () => shown(find.textContaining('cannot be read')), 'the refusal');
    final said = tester.widget<ErrorLine>(find.byKey(const ValueKey('otherVaultError'))).message!;
    expect(said, startsWith('1 entry on this device cannot be read'));
    expect(said, contains('save a backup in Settings, Backup, and erase this device'));
    expect(said, endsWith("add this device's entries to the account."));
    expect((mine.vaultId, mine.damaged.length), (ownId, 1));
    await tester.pumpAndSettle();
    await tap(tester, 'otherVaultReplace');
    await tester.pumpAndSettle();
    expect(shown(find.byKey(const ValueKey('otherVaultReplaceConfirm'))), isTrue, reason: 'the other way is open');

    await tester.tap(find.text('Cancel').last);
    await tester.pumpAndSettle();
    await tap(tester, 'otherVaultCancel');
    await waitFor(tester, () => !shown(find.byKey(const ValueKey('otherVaultBring'))), 'the choice to close');
    await tester.pumpWidget(const SizedBox());
    server.devices.removeWhere((_, device) => device['name'] == 'Laptop');
    await tester.runAsync(() async {
      final backup = exportBackup(mine);
      await mine.erase();
      await mine.create(newPassword, entries: await readBackup(backup, newPassword, mine.crypto));
    });
    await signInToTheOtherVault(tester, mine);
    await tap(tester, 'otherVaultBring');
    await waitFor(tester, () => shown(find.text('Signed in as user@example.test')), 'the account');
    expect(mine.hosts.map((h) => h.name), ['Backup box', 'Database', 'Database, edited here']);
  });

  testVaults('Back does nothing while the joined vault is being written', (tester) async {
    tall(tester);
    final (account, _) = await vaultWith(tester, 'a', 'Database', secret: password, registered: true);
    final (mine, _) = await vaultWith(tester, 'b', 'Backup box', secret: newPassword);
    final ownId = mine.vaultId;
    await signInToTheOtherVault(tester, mine);
    await tester.ensureVisible(find.byKey(const ValueKey('otherVaultBring')));
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('otherVaultBring')));
      while (mine.vaultId == ownId) {
        await Future<void>.delayed(Duration.zero);
      }
      await tester.binding.handlePopRoute();
    });
    await tester.pump();
    expect(shown(find.byKey(const ValueKey('syncSignIn'))), isFalse, reason: 'not back to the sign-in form');
    await waitFor(tester, () => shown(find.text('Signed in as user@example.test')), 'the account');
    expect(mine.vaultId, account.vaultId);
    expect(server.devices.values.firstWhere((d) => d['name'] != 'Office PC')['status'], 'active');
    await waitFor(tester, () => mine.waitingChanges == 0, 'the upload');
  });

  testVaults('or be replaced after a confirmation; leaving the choice changes nothing and removes the device', (
    tester,
  ) async {
    tall(tester);
    final (account, _) = await vaultWith(tester, 'a', 'Database', secret: password, registered: true);
    final (mine, _) = await vaultWith(tester, 'b', 'Backup box', secret: newPassword);
    final ownId = mine.vaultId;
    await signInToTheOtherVault(tester, mine);
    await tester.binding.handlePopRoute();
    await waitFor(tester, () => shown(find.byKey(const ValueKey('syncAddress'))), 'the form');
    expect(mine.vaultId, ownId);
    await waitFor(
      tester,
      () => server.devices.values.every((d) => d['name'] == 'Office PC' || d['status'] == 'revoked'),
      'the device to leave the account',
    );
    server.devices.removeWhere((_, d) => d['name'] != 'Office PC');

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await signInToTheOtherVault(tester, mine);
    await tap(tester, 'otherVaultReplace');
    await tester.pumpAndSettle();
    expect(find.textContaining('with 1 host and everything else in it'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('otherVaultReplaceConfirm')));
    await waitFor(tester, () => shown(find.text('Signed in as user@example.test')), 'the account');
    expect(mine.vaultId, account.vaultId);
    expect(mine.hosts.map((h) => h.name), ['Database']);
  });

  testVaults('recovery from the sign-in page of a new device ends in the open vault', (tester) async {
    tall(tester);
    final (_, key) = await vaultWith(tester, 'a', 'Database', secret: password, registered: true);
    final empty = (await tester.runAsync(() async {
      final v = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/new.json'));
      await v.load();
      return v;
    }))!;
    await tester.pumpWidget(app(empty));
    await waitFor(tester, () => shown(find.byKey(const ValueKey('connectServer'))), 'the first screen');
    await tap(tester, 'connectServer');
    await tester.pumpAndSettle();
    await fillAccountForm(tester, 'chooseSignIn');
    await tap(tester, 'signInForgot');
    await tester.pumpAndSettle();
    String typed(String key) => tester.widget<TextFormField>(find.byKey(ValueKey(key))).controller!.text;
    expect((typed('recoverAddress'), typed('recoverEmail')), ('sync.example.test', 'user@example.test'));
    await tester.enterText(find.byKey(const ValueKey('recoverKey')), key!);
    await tester.enterText(find.byKey(const ValueKey('newPassword')), newPassword);
    await tester.enterText(find.byKey(const ValueKey('newPasswordConfirm')), newPassword);
    await tap(tester, 'recover');
    await waitFor(tester, () => shown(find.text('Database')), 'the host in the open vault');
    await waitFor(tester, () => shown(find.byIcon(Icons.cloud_done_outlined)), 'the sync');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('syncSignIn')), findsNothing);
  });

  testVaults('a problem shows with the last sync and what waits; all other devices are signed out at once', (
    tester,
  ) async {
    tall(tester);
    final (mine, _) = await vaultWith(tester, 'a', 'Database', secret: password, registered: true);
    for (final name in ['Phone', 'Tablet']) {
      server.devices[name] = {'id': name, 'name': name, 'status': 'active', 'token': testSecret()};
    }
    await tester.pumpWidget(app(mine));
    await waitFor(tester, () => shown(find.byKey(const ValueKey('openSync'))), 'the main screen');
    await tester.tap(find.byKey(const ValueKey('openSync')));
    await waitFor(tester, () => shown(find.byKey(const ValueKey('signOutOtherDevices'))), 'the devices');
    await tap(tester, 'syncNow');
    await waitFor(tester, () => shown(find.text('Synced just now')), 'a sync');

    await tap(tester, 'signOutOtherDevices');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('signOutOtherDevicesConfirm')));
    await waitFor(tester, () => !shown(find.text('Tablet')), 'the shorter list');
    expect([
      for (final n in ['Phone', 'Tablet']) server.devices[n]!['status'],
    ], everyElement('revoked'));
    expect(find.byKey(const ValueKey('signOutOtherDevices')), findsNothing);

    server.refuse = 'something_new';
    await tester.runAsync(
      () => mine.put(HostEntry(id: mine.newId(), name: 'New', host: 'new.example.com', username: 'ops')),
    );
    await tap(tester, 'syncNow');
    await waitFor(tester, () => shown(find.byKey(const ValueKey('syncDetails'))), 'the problem');
    final details = tester.widget<Text>(find.byKey(const ValueKey('syncDetails'))).data!;
    expect(details, contains('Synced just now'));
    expect(details, contains('1 change here waits to be sent.'));
  });

  testVaults('machines are read from a cloud only after the account is synced', (tester) async {
    tall(tester);
    final clouds = FakeClouds()..droplets.add(droplet(1, 'web', publicIp: '203.0.113.1'));
    final (mine, _) = await vaultWith(tester, 'a', 'Database', secret: password, registered: true);
    await tester.runAsync(
      () => mine.putAll([
        const GroupEntry(id: 'group', name: 'Cloud'),
        CloudLinkEntry(
          id: 'link',
          provider: CloudProvider.digitalOcean,
          groupId: 'group',
          hostIdSeed: 'seed',
          credentials: {'token': clouds.token},
          refreshOnStart: true,
        ),
      ]),
    );
    CloudRefresher.use(CloudRefresher(mine, connect: clouds.connect));
    server.refuse = 'something_new';
    await tester.pumpWidget(app(mine));
    await waitFor(tester, () => shown(find.byKey(const ValueKey('openSync'))), 'the main screen');
    bool? synced;
    Future<void> sync() async {
      synced = null;
      CloudRefresher.of(mine).pullFirst!().then((done) => synced = done).ignore();
      await waitFor(tester, () => synced != null, 'the sync');
    }

    await sync();
    expect(synced, isFalse);
    expect(clouds.requests, isEmpty);
    server.refuse = null;
    await sync();
    expect(synced, isTrue);

    CloudRefresher.of(mine).refresh(mine.cloudLinks.single).ignore();
    await waitFor(tester, () => mine.hosts.any((host) => host.name == 'web'), 'the machine');
  });
}
