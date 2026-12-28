import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/sync/account_service.dart';
import 'package:tildeck/sync/sync_engine.dart';
import 'package:tildeck/sync/sync_server.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';

import 'account_support.dart';
import 'test_secrets.dart';

final unanswered = throwsA(isA<SyncFailure>().having((e) => e.unreachable, 'unreachable', isTrue));

Future<void> addHost(Device device, String name) => device.vault.put(
  HostEntry(id: device.vault.newId(), name: name, host: '${name.toLowerCase()}.example.com', username: 'ops'),
);

Future<void> recoverOn(
  Device device,
  String recoveryKey, {
  Future<bool> Function(DateTime) keep = neverAsked,
  String? code,
}) => device.accounts.recover(
  keepAccount: keep,
  address: address,
  email: email,
  recoveryKey: recoveryKey,
  newPassword: newPassword,
  deviceName: device.name,
  totpCode: code,
);

Future<PendingDevice?> signIn(Device device, {String as = email, bool restore = false}) =>
    device.accounts.signIn(address: address, email: as, password: password, deviceName: device.name, restore: restore);

void main() {
  useFakeServerForEachTest();

  test('a device that waits for approval is noticed within minutes, and no longer once it was approved', () async {
    var now = DateTime.now();
    await withClock(Clock(() => now), () async {
      final (a, _) = await registered();
      await a.engine.sync();
      expect(a.engine.details!.hasWaitingDevice, isFalse);
      final waiting = await signIn(await Device('phone').load());
      await a.engine.sync();
      expect(a.engine.details!.hasWaitingDevice, isFalse, reason: 'the account is not read at every sync');
      now = now.add(const Duration(minutes: 2));
      await a.engine.sync();
      expect(a.engine.details!.hasWaitingDevice, isTrue);
      server.devices[waiting!.pending.deviceId]!['status'] = 'active';
      now = now.add(const Duration(minutes: 2));
      await a.engine.sync();
      expect(a.engine.details!.hasWaitingDevice, isFalse);
    });
  });

  group('a new recovery key', () {
    test('replaces the old one on the server', () async {
      final (a, old) = await registered();
      final fresh = await a.accounts.newRecoveryKey(password);
      expect(server.paths, isNot(contains('/api/account/recovery-key')), reason: 'showing it changes nothing');

      await expectLater(
        a.accounts.replaceRecoveryKey(password: 'not-the-password', recoveryKey: fresh),
        throwsA(isA<WrongMasterPassword>()),
      );
      expect(server.paths, isNot(contains('/api/account/recovery-key')));

      await a.accounts.replaceRecoveryKey(password: password, recoveryKey: fresh);
      final c = await Device('c').load();
      await expectLater(recoverOn(c, old), failsWith('recovery_failed'));
      await recoverOn(c, fresh);
      await c.engine.sync();
      expect(c.vault.hosts.single.name, 'Database');
    });

    test('needs a code with two-factor sign-in, and a wrong one leaves the old key valid', () async {
      final (a, old) = await registered();
      server.totpEnabled = true;
      final fresh = await a.accounts.newRecoveryKey(password);
      Future<void> replace([String? code]) =>
          a.accounts.replaceRecoveryKey(password: password, recoveryKey: fresh, totpCode: code);
      await expectLater(replace(), throwsA(isA<TotpRequired>()));
      await expectLater(replace(otherCode(server.totpCode)), failsWith('invalid_totp'));
      await recoverOn(await Device('c').load(), old, code: server.totpCode);
    });

    test('whose answer was lost can be sent again, and is the one that works', () async {
      final (a, _) = await registered();
      final fresh = await a.accounts.newRecoveryKey(password);
      Future<void> replace() => a.accounts.replaceRecoveryKey(password: password, recoveryKey: fresh);
      server.losesAnswersOf.add('/api/account/recovery-key');
      await expectLater(replace(), unanswered);
      server.losesAnswersOf.clear();
      await replace();
      await recoverOn(await Device('c').load(), fresh);
    });

    test('is not sent once the vault locks', () async {
      final (a, old) = await registered();
      final fresh = await a.accounts.newRecoveryKey(password);
      final replacing = expectLater(
        a.accounts.replaceRecoveryKey(password: password, recoveryKey: fresh),
        throwsA(anything),
      );
      a.vault.lock();
      await replacing;
      expect(server.paths, isNot(contains('/api/account/recovery-key')));
      await recoverOn(await Device('c').load(), old);
    });
  });

  group('changing the email address', () {
    const moved = 'new@example.test';

    test('waits for the link, and then every device signs in with the new address', () async {
      final (a, _) = await registered();
      final b = await secondDevice();
      await a.engine.loadDetails();
      expect(a.engine.details!.emailChangeAvailable, isTrue);

      await a.accounts.changeEmail(password: password, email: moved);
      await b.engine.loadDetails();
      expect(b.engine.details!.pendingEmail, moved);
      expect(b.vault.account!.email, email, reason: 'not confirmed yet');

      server.confirmEmail();
      for (final device in [a, b]) {
        final cursor = device.vault.cursor;
        await device.engine.loadDetails();
        expect(device.engine.details!.pendingEmail, isNull);
        expect(device.vault.account!.email, moved);
        expect(device.vault.cursor, cursor, reason: 'the same sign-in goes on');
        await device.engine.sync();
        expect(device.engine.problem, isNull);
      }
      expect(await a.opensWith(password), isTrue);
      server.expireToken(a.vault.account!.deviceId);
      expect(await signIn(a, as: a.vault.account!.email), isNull);
    });

    test('can be cancelled from another device', () async {
      final (a, _) = await registered();
      final b = await secondDevice();
      await a.accounts.changeEmail(password: password, email: moved);
      await b.accounts.cancelEmailChange();
      await a.engine.loadDetails();
      expect(a.engine.details!.pendingEmail, isNull);
      await a.accounts.cancelEmailChange();
    });

    test('is refused for the same address, without email on the server, and with the password of before', () async {
      final (a, _) = await registered();
      final b = await secondDevice();
      Future<void> change(Device device, String to) => device.accounts.changeEmail(password: password, email: to);
      await expectLater(change(a, email), failsWith('email_taken'));
      server.sendsEmail = false;
      await expectLater(change(a, moved), failsWith('email_unavailable'));
      server.sendsEmail = true;
      await a.accounts.changePassword(current: password, newPassword: newPassword, signOutOtherDevices: false);
      await expectLater(change(b, moved), throwsA(isA<PasswordChangedElsewhere>()));
      expect(server.pendingEmail, isNull);
    });
  });

  group('deleting the account', () {
    test('stops syncing everywhere, keeps every vault, and taking it back goes on without an approval', () async {
      final (a, _) = await registered();
      final b = await secondDevice();
      final id = a.vault.account!.deviceId, token = a.vault.account!.token;

      final eraseAt = await a.accounts.deleteAccount(password: password, shownDays: server.deletionDays);
      expect(eraseAt, server.eraseAt);
      await addHost(b, 'Waiting');
      for (final device in [a, b]) {
        await device.engine.sync();
        expect(device.engine.problem, SyncProblem.deletionScheduled);
        expect(device.vault.account!.eraseAt, eraseAt);
        expect(device.vault.hosts, isNotEmpty);
      }
      expect(a.vault.account!.deviceId, id);
      expect(a.vault.account!.token == token, isTrue, reason: 'the token is what proves the device');

      expect(await a.opensWith(password), isTrue);
      expect(a.vault.account!.eraseAt, eraseAt, reason: 'kept in the vault file');

      await expectLater(signIn(a), throwsA(isA<DeletionScheduled>().having((e) => e.eraseAt, 'date', eraseAt)));
      expect(await signIn(a, restore: true), isNull);
      expect(a.vault.account!.deviceId, id);
      for (final device in [b, a]) {
        await device.engine.sync();
        expect(device.engine.problem, isNull);
        expect(device.vault.account!.eraseAt, isNull);
        expect(device.vault.hosts.map((h) => h.name), ['Database', 'Waiting']);
      }
    });

    test('whose answer was lost is found out by asking again', () async {
      final (a, _) = await registered();
      server.losesAnswersOf.add('/api/account/delete');
      await expectLater(a.accounts.deleteAccount(password: password, shownDays: server.deletionDays), unanswered);
      server.losesAnswersOf.clear();
      expect(await a.accounts.deleteAccount(password: password, shownDays: server.deletionDays), server.eraseAt);
      expect(a.engine.problem, SyncProblem.deletionScheduled);
    });

    test('at once leaves the vault without an account', () async {
      final (a, _) = await registered();
      server.deletionDays = 0;
      expect(await a.accounts.deleteAccount(password: password, shownDays: server.deletionDays), isNull);
      expect(server.account == null, isTrue);
      expect(a.vault.account == null, isTrue);
      expect(await a.opensWith(password), isTrue);
      expect(a.vault.hosts.single.name, 'Database');
    });

    test('at once while the vault locks still disconnects it when it opens', () async {
      final (a, _) = await registered();
      server
        ..deletionDays = 0
        ..duringAnswer = () async => a.vault.lock();
      expect(await a.accounts.deleteAccount(password: password, shownDays: server.deletionDays), isNull);
      server.duringAnswer = null;
      expect(a.vault.status, VaultStatus.locked);
      expect(await a.vault.unlock(password), isTrue);
      await untilTrue(() => a.vault.account == null);
      expect(a.vault.hosts.single.name, 'Database');
    });

    test('while the vault locks is known when it opens again without a connection', () async {
      final (a, _) = await registered();
      server.duringAnswer = () async => a.vault.lock();
      final eraseAt = await a.accounts.deleteAccount(password: password, shownDays: server.deletionDays);
      server
        ..duringAnswer = null
        ..offline = true;
      expect(await a.vault.unlock(password), isTrue);
      await untilTrue(() => a.vault.account!.eraseAt != null);
      await a.engine.sync();
      expect(a.vault.account!.eraseAt, eraseAt);
      expect(a.engine.problem, SyncProblem.deletionScheduled);
    });

    test('is refused when the server now gives less time than the user read', () async {
      final (a, _) = await registered();
      server.deletionDays = 0;
      await expectLater(a.accounts.deleteAccount(password: password, shownDays: 7), failsWith('deletion_days_changed'));
      expect(server.account == null, isFalse);
    });

    test('taken back elsewhere is not announced again without a connection', () async {
      final (a, _) = await registered();
      final b = await secondDevice();
      await a.accounts.deleteAccount(password: password, shownDays: server.deletionDays);
      await b.engine.sync();
      server
        ..eraseAt = null
        ..totpRequired = true;
      expect(await signIn(a, restore: true), isNull);
      expect(a.vault.account!.eraseAt, isNull);
      await a.engine.sync();
      await b.engine.sync();
      expect(b.vault.account!.eraseAt, isNull);
      server.offline = true;
      for (final device in [a, b]) {
        await device.engine.sync();
        expect(device.engine.problem, SyncProblem.twoFactorRequired);
      }
    });

    test('taken back after signing out of sync does not sign the device in again', () async {
      final (a, _) = await registered();
      await a.accounts.deleteAccount(password: password, shownDays: server.deletionDays);
      final answer = Completer<void>();
      server.duringAnswer = () => server.eraseAt == null ? answer.future : Future.value();
      final keeping = expectLater(signIn(a, restore: true), throwsStateError);
      await untilTrue(() => server.eraseAt == null);
      server.duringAnswer = null;
      await a.accounts.signOut();
      answer.complete();
      await keeping;
      expect(a.vault.account == null, isTrue);
    });

    test('needs the master password, and a code with two-factor sign-in', () async {
      final (a, _) = await registered();
      await expectLater(
        a.accounts.deleteAccount(password: 'nope', shownDays: server.deletionDays),
        throwsA(isA<WrongMasterPassword>()),
      );
      server.totpEnabled = true;
      await expectLater(
        a.accounts.deleteAccount(password: password, shownDays: server.deletionDays),
        throwsA(isA<TotpRequired>()),
      );
      await expectLater(
        a.accounts.deleteAccount(
          password: password,
          shownDays: server.deletionDays,
          totpCode: otherCode(server.totpCode),
        ),
        failsWith('invalid_totp'),
      );
      expect(server.eraseAt, isNull);
      expect(
        await a.accounts.deleteAccount(password: password, shownDays: server.deletionDays, totpCode: server.totpCode),
        isNotNull,
      );
    });

    test('a second device that takes it back later keeps its sign-in', () async {
      final (a, _) = await registered();
      final b = await secondDevice();
      await a.accounts.deleteAccount(password: password, shownDays: server.deletionDays);
      await b.engine.sync();
      expect(await signIn(b, restore: true), isNull);

      final before = a.vault.account!.token;
      expect(await signIn(a, restore: true), isNull);
      expect(a.vault.account!.token == before, isTrue);
      await a.engine.sync();
      expect(a.engine.problem, isNull);
    });

    test('and taking it back with a lost answer leaves the device signed in, and can be asked again', () async {
      final (a, _) = await registered();
      await a.accounts.deleteAccount(password: password, shownDays: server.deletionDays);
      server.losesAnswersOf.add('/api/account/restore');
      await expectLater(signIn(a, restore: true), unanswered);
      expect(server.eraseAt, isNull);
      server.losesAnswersOf.clear();
      expect(await signIn(a, restore: true), isNull);
      await a.engine.sync();
      expect(a.engine.problem, isNull);
      expect(server.devices.values.single['status'], 'active');
    });

    test('and a lock while taking it back leaves the device signed in', () async {
      final (a, _) = await registered();
      await a.accounts.deleteAccount(password: password, shownDays: server.deletionDays);
      server.duringAnswer = () async {
        if (server.eraseAt == null) a.vault.lock();
      };
      await expectLater(signIn(a, restore: true), throwsStateError);
      server.duringAnswer = null;
      expect(await a.vault.unlock(password), isTrue);
      await a.engine.sync();
      expect(a.engine.problem, isNull);
      expect(a.vault.account!.eraseAt, isNull);
    });

    test('a new device can take it back, and waits for approval', () async {
      final (a, _) = await registered();
      await a.accounts.deleteAccount(password: password, shownDays: server.deletionDays);
      final c = await Device('c').load();
      await expectLater(signIn(c), throwsA(isA<DeletionScheduled>()));
      final pending = (await signIn(c, restore: true))!;
      expect(await pending.collect(), isFalse);
      pending.abandon();
      await a.engine.sync();
      expect(a.engine.problem, isNull);
    });

    test('a device that was offline says when, and after the date that it is signed out', () async {
      final (a, _) = await registered();
      await a.accounts.deleteAccount(password: password, shownDays: server.deletionDays);
      server.offline = true;
      await a.engine.sync();
      expect(a.engine.problem, SyncProblem.deletionScheduled);
      server
        ..offline = false
        ..tokens.clear()
        ..eraseAt = null
        ..account = null;
      await a.vault.updateAccount(a.vault.account!.withEraseAt(DateTime.now().subtract(const Duration(hours: 1))));
      await a.engine.sync();
      expect(a.engine.problem, SyncProblem.signedOut);
      expect(a.vault.account!.eraseAt, isNotNull);
      expect(a.vault.hosts.single.name, 'Database');
    });

    test('a device signed out of an account that was kept can sign in again after the date', () async {
      final (a, _) = await registered();
      final b = await secondDevice();
      await a.accounts.deleteAccount(password: password, shownDays: server.deletionDays);
      await b.engine.sync();
      await signIn(a, restore: true);
      server.expireToken(b.vault.account!.deviceId);
      await b.vault.updateAccount(b.vault.account!.withEraseAt(DateTime.now().subtract(const Duration(hours: 1))));
      await b.engine.sync();
      expect(b.engine.problem, SyncProblem.signedOut);
      expect(await signIn(b), isNull);
      await b.engine.sync();
      expect(b.engine.problem, isNull);
      expect(b.vault.account!.eraseAt, isNull);
    });

    test('recovery says so before it keeps the account, and changes nothing when declined', () async {
      final (a, rk) = await registered();
      final eraseAt = await a.accounts.deleteAccount(password: password, shownDays: server.deletionDays);
      final asked = <DateTime>[];
      Future<void> recover(bool keep) async => recoverOn(
        await Device('c').load(),
        rk,
        keep: (date) async {
          asked.add(date);
          return keep;
        },
      );
      await expectLater(recover(false), throwsA(isA<DeletionScheduled>()));
      expect(server.eraseAt, eraseAt);
      expect(server.passwordChanges, 0);

      await recover(true);
      expect(asked, [eraseAt, eraseAt]);
      expect(server.eraseAt, isNull);
    });
  });

  group('two-factor sign-in the server requires', () {
    test('stops syncing until it is on, with the same token and nothing lost', () async {
      final (a, _) = await registered();
      server.totpRequired = true;
      await addHost(a, 'Waiting');
      final token = a.vault.account!.token;
      await a.engine.sync();
      expect(a.engine.problem, SyncProblem.twoFactorRequired);
      expect(a.engine.details!.twoFactorRequired, isTrue);
      expect(server.records, hasLength(1));

      expect(await a.opensWith(password), isTrue);
      await a.engine.sync();
      expect(a.engine.problem, SyncProblem.twoFactorRequired, reason: 'never signed out');

      await a.accounts.startTwoFactor();
      await a.accounts.confirmTwoFactor(server.totpCode);
      await a.engine.sync();
      expect(a.engine.problem, isNull);
      expect(a.vault.account!.token == token, isTrue);
      expect(a.engine.details!.twoFactorOn, isTrue);
      expect(server.records, hasLength(2));
      await expectLater(a.accounts.disableTwoFactor(server.totpCode), failsWith('totp_required_by_server'));
    });

    test('is announced while there is still time', () async {
      final (a, _) = await registered();
      final due = DateTime.now().toUtc().add(const Duration(days: 3));
      server
        ..totpRequired = true
        ..totpDue = due;
      await a.engine.sync();
      expect(a.engine.problem, isNull);
      await a.engine.loadDetails();
      expect(a.engine.details!.twoFactorDue, due);
    });

    test('is known from the sign-in itself, and does not read as a wrong password', () async {
      await registered();
      server.totpRequired = true;
      final b = await Device('b').load();
      final pending = (await signIn(b))!;
      server.devices[pending.pending.deviceId]!['status'] = 'active';
      expect(await pending.collect(), isTrue);
      expect(b.vault.status, VaultStatus.unlocked);
      expect(b.engine.problem, SyncProblem.twoFactorRequired);
      await expectLater(
        b.accounts.changePassword(current: password, newPassword: newPassword),
        failsWith('totp_setup_required'),
      );
      expect(
        await b.accounts.deleteAccount(password: password, shownDays: server.deletionDays),
        isNotNull,
        reason: 'leaving is always possible',
      );
    });
  });

  test('signing out the other devices uses one request, and one for each on an older server', () async {
    for (final older in [false, true]) {
      server.older = older;
      final (a, _) = await registered(name: 'a$older');
      await secondDevice(name: 'b$older');
      server.paths.clear();
      await a.accounts.signOutOtherDevices();
      expect(server.devices.values.where((d) => d['status'] == 'active').single['name'], 'Office PC');
      expect(server.paths.where((p) => p.endsWith('/revoke')), hasLength(older ? 1 : 0));
      server
        ..devices.clear()
        ..account = null;
    }
  });

  test('an older server offers only what it can do', () async {
    server.older = true;
    final (a, _) = await registered();
    await a.engine.loadDetails();
    final details = a.engine.details!;
    expect(a.engine.problem, isNull);
    expect(
      (details.changesAccount, details.emailChangeAvailable, details.pendingEmail, details.twoFactorRequired),
      (false, false, null, false),
    );
    expect(details.twoFactorDue, isNull);
    expect(details.devices.single.name, 'Office PC');
  });

  test('an older answer about the account does not replace a newer one', () async {
    final (a, _) = await registered();
    final slow = Completer<void>();
    var asked = 0;
    server.duringAnswer = () => asked++ == 0 ? slow.future : Future.value();
    final first = a.engine.loadDetails();
    await untilTrue(() => asked == 1);
    server.totpEnabled = true;
    await a.engine.loadDetails();
    slow.complete();
    await first;
    expect(a.engine.details!.twoFactorOn, isTrue);
  });

  test('reading the account clears a deletion that another device took back', () async {
    final (a, _) = await registered();
    await a.accounts.deleteAccount(password: password, shownDays: server.deletionDays);
    server.eraseAt = null;
    await a.engine.loadDetails();
    expect(a.vault.account!.eraseAt, isNull);
    expect(a.engine.problem, isNull);
  });

  test('a two-factor stop is still known when the connection drops', () async {
    final (a, _) = await registered();
    server.totpRequired = true;
    await a.engine.sync();
    server.offline = true;
    await a.engine.sync();
    expect(a.engine.problem, SyncProblem.twoFactorRequired);
  });

  test('account details that a change made stale are forgotten when they cannot be read again', () async {
    final (a, _) = await registered();
    await a.engine.loadDetails();
    server.offline = true;
    await expectLater(a.engine.loadDetails(), throwsA(isA<SyncFailure>()));
    expect(a.engine.details, isNotNull);
    await expectLater(a.engine.reloadDetails(), throwsA(isA<SyncFailure>()));
    expect(a.engine.details, isNull);
  });
}
