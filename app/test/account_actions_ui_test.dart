import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/app.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/server_check.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/vault/password_rules.dart';
import 'package:tildeck/vault/vault.dart';

import 'account_support.dart';
import 'connect_support.dart';
import 'test_secrets.dart';
import 'waits.dart';

Finder keyed(String key) => find.byKey(ValueKey(key));

bool shown(String key) => keyed(key).evaluate().isNotEmpty;

bool enabled(WidgetTester tester, String key) => tester.widget<ButtonStyleButton>(keyed(key)).enabled;

void main() {
  useFakeServerForEachTest();

  final t = lookupAppLocalizations(const Locale('en'));

  void testApp(String description, Future<void> Function(WidgetTester tester) body) =>
      testWidgets(description, (tester) async {
        tester.view.physicalSize = const Size(560, 2600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await body(tester);
        await tester.pumpWidget(const SizedBox());
      });

  Future<void> start(WidgetTester tester, PersonalVault vault) => tester.pumpWidget(
    TildeckApp(
      vault: vault,
      commonPasswords: CommonPasswords({}),
      checker: ServerChecker(client: server.client),
      syncClient: server.client,
      connector: SshConnector(knownHosts: MemoryKnownHosts()),
      showKeyBar: false,
    ),
  );

  Future<void> leave(WidgetTester tester, PersonalVault vault) async {
    await tester.pumpWidget(const SizedBox());
    var written = false;
    unawaited(vault.flush().then((_) => written = true));
    await tester.until(() => written, 'the vault to be written');
  }

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.until(() => shown(key), key);
    await tester.ensureVisible(keyed(key));
    await tester.pumpAndSettle();
    await tester.tap(keyed(key));
    await tester.pump();
  }

  Future<void> type(WidgetTester tester, String key, String text) async {
    await tester.until(() => shown(key), key);
    await tester.enterText(keyed(key), text);
    await tester.pump();
  }

  Future<void> say(WidgetTester tester, String text) async {
    await tester.until(() => find.text(text).evaluate().isNotEmpty, 'the text "$text"');
  }

  Future<PersonalVault> openAccount(WidgetTester tester, {bool syncs = true}) async {
    final vault = (await tester.runAsync(() async => (await registered()).$1.handOver()))!;
    await start(tester, vault);
    await tap(tester, 'openSync');
    await tap(tester, 'syncNow');
    if (syncs) await tester.until(() => find.text(t.syncedJustNow).evaluate().isNotEmpty, 'a sync');
    return vault;
  }

  Future<String> showNewKey(WidgetTester tester) async {
    await tap(tester, 'openNewRecoveryKey');
    await type(tester, 'ownerPassword', password);
    await tap(tester, 'showNewRecoveryKey');
    await tester.until(() => shown('recoveryKey'), 'the new key');
    return tester.widget<SelectableText>(keyed('recoveryKey')).data!;
  }

  Future<void> keep(WidgetTester tester) async {
    await tap(tester, 'keepAccount');
    await type(tester, 'signInAgainPassword', password);
    await tap(tester, 'masterPasswordContinue');
  }

  testApp('a new recovery key is sent only after it was saved', (tester) async {
    final vault = await openAccount(tester);
    final before = server.account!['recovery_auth_key'];
    final first = await showNewKey(tester);
    expect(find.text(t.newRecoveryKeySave), findsOneWidget);
    expect(enabled(tester, 'recoveryContinue'), isFalse);
    await tap(tester, 'recoveryBack');
    await say(tester, t.recoveryKeyUnchanged);
    expect(server.account!['recovery_auth_key'] == before, isTrue);

    final second = await showNewKey(tester);
    expect(second == first, isFalse);
    server.totpEnabled = true;
    await tap(tester, 'recoverySaved');
    await tap(tester, 'recoveryContinue');
    await type(tester, 'totpCode', otherCode(server.totpCode));
    await tap(tester, 'totpCodeContinue');
    await say(tester, '${t.errorInvalidTotp} ${t.recoveryKeyUnchanged}');
    expect(server.account!['recovery_auth_key'] == before, isTrue);

    await tap(tester, 'recoveryContinue');
    await type(tester, 'totpCode', server.totpCode);
    await tap(tester, 'totpCodeContinue');
    await say(tester, t.recoveryKeyReplaced);
    expect(server.account!['recovery_auth_key'] == before, isFalse);
    await tester.pumpAndSettle();
    expect(shown('recoveryKey'), isFalse);
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(find.text(t.recoveryKeyUnchanged), findsNothing);
    await leave(tester, vault);
  });

  testApp('a recovery key whose answer is lost says to keep both, also after leaving', (tester) async {
    final vault = await openAccount(tester);
    final key = await showNewKey(tester);
    server.losesAnswersOf.add('/api/account/recovery-key');
    await tap(tester, 'recoverySaved');
    await tap(tester, 'recoveryContinue');
    await say(tester, t.recoveryKeyUnknown);
    expect(tester.widget<SelectableText>(keyed('recoveryKey')).data == key, isTrue, reason: 'still there to copy');
    await tap(tester, 'recoveryBack');
    await say(tester, t.recoveryKeyUnknownLeft);
    await leave(tester, vault);
  });

  testApp('locking while a new recovery key is shown leaves the old one', (tester) async {
    final vault = await openAccount(tester);
    final before = server.account!['recovery_auth_key'];
    await showNewKey(tester);
    vault.lock();
    await tester.pump();
    await tester.until(() => !shown('recoveryKey'), 'the lock screen');
    expect(find.text(t.recoveryKeyUnchanged), findsOneWidget);
    expect(server.account!['recovery_auth_key'] == before, isTrue);
    await leave(tester, vault);
  });

  testApp('locking while the new key is on its way still says which key works', (tester) async {
    final vault = await openAccount(tester);
    final before = server.account!['recovery_auth_key'];
    await showNewKey(tester);
    await tap(tester, 'recoverySaved');
    server.duringAnswer = () async {
      server.duringAnswer = null;
      vault.lock();
    };
    await tap(tester, 'recoveryContinue');
    await say(tester, t.recoveryKeyReplaced);
    expect(server.account!['recovery_auth_key'] == before, isFalse);
    await tester.until(() => shown('unlock') || shown('forgotPassword'), 'the lock screen');
    await leave(tester, vault);
  });

  testApp('locking while the code is asked for sends nothing and says so', (tester) async {
    final vault = await openAccount(tester);
    final before = server.account!['recovery_auth_key'];
    await showNewKey(tester);
    server.totpEnabled = true;
    await tap(tester, 'recoverySaved');
    await tap(tester, 'recoveryContinue');
    await tester.until(() => shown('totpCode'), 'the code question');
    vault.lock();
    await say(tester, t.recoveryKeyUnchanged);
    expect(server.account!['recovery_auth_key'] == before, isTrue);
    await leave(tester, vault);
  });

  testApp('locking while the account is being deleted keeps the lock screen and the date', (tester) async {
    final vault = await openAccount(tester);
    await tap(tester, 'openDeleteAccount');
    await type(tester, 'ownerPassword', password);
    await type(tester, 'deleteWord', 'DELETE');
    server.duringAnswer = () async {
      server.duringAnswer = null;
      vault.lock();
    };
    await tap(tester, 'deleteAccount');
    await tester.until(() => server.eraseAt != null && shown('forgotPassword'), 'the lock screen');
    await tester.until(() => find.textContaining('will be deleted on').evaluate().isNotEmpty, 'the date');
    await tester.pumpAndSettle();
    expect(shown('forgotPassword'), isTrue);
    await leave(tester, vault);
  });

  testApp('a refused confirmation email shows the error and can be asked for again', (tester) async {
    server
      ..refuse = 'email_not_verified'
      ..emailVerified = false
      ..resendsLeft = 0;
    final vault = await openAccount(tester, syncs: false);
    await tap(tester, 'resendVerification');
    await say(tester, t.errorRateLimited);
    await tester.pumpAndSettle();
    expect(find.text(t.emailSent), findsNothing);
    expect(enabled(tester, 'resendVerification'), isTrue);

    server.resendsLeft = 1;
    await tap(tester, 'resendVerification');
    await say(tester, t.emailSent);
    expect(enabled(tester, 'resendVerification'), isFalse);
    await leave(tester, vault);
  });

  testApp('asking for the confirmation email after the address was confirmed starts the sync', (tester) async {
    server
      ..refuse = 'email_not_verified'
      ..emailVerified = false;
    final vault = await openAccount(tester, syncs: false);
    await tester.until(() => shown('resendVerification'), 'the request for the email');
    server
      ..refuse = null
      ..emailVerified = true;
    await tap(tester, 'resendVerification');
    await tester.until(() => !shown('resendVerification'), 'the sync');
    expect(find.text(t.emailSent), findsNothing);
    await leave(tester, vault);
  });

  testApp('the app does not say that the confirmation email was sent when it cannot tell', (tester) async {
    server
      ..refuse = 'email_not_verified'
      ..emailVerified = false;
    final vault = await openAccount(tester, syncs: false);
    await tester.until(() => shown('resendVerification'), 'the request for the email');
    server
      ..refuse = null
      ..emailVerified = true
      ..losesAnswersOf.add('/api/account');
    await tap(tester, 'resendVerification');
    await tester.until(() => !shown('resendVerification'), 'the sync');
    expect(find.text(t.emailSent), findsNothing);
    await leave(tester, vault);
  });

  testApp('the email address changes through a link, and can be cancelled', (tester) async {
    final vault = await openAccount(tester);
    Future<void> change() async {
      await tap(tester, 'openChangeEmail');
      await type(tester, 'newEmail', ' New@example.test ');
      await type(tester, 'ownerPassword', password);
      await tap(tester, 'sendEmailLink');
      await tester.until(() => shown('pendingEmail'), 'the waiting address');
    }

    await change();
    expect(find.text('new@example.test'), findsOneWidget);
    expect(shown('openChangeEmail'), isFalse);
    server.losesAnswersOf.add('/api/account');
    await tap(tester, 'cancelEmailChange');
    await tester.until(() => !shown('pendingEmail'), 'the cancelled change');
    expect(server.pendingEmail, isNull);
    server.losesAnswersOf.clear();
    await tap(tester, 'syncNow');

    await change();
    server.confirmEmail();
    await tap(tester, 'syncNow');
    await say(tester, 'Signed in as new@example.test');
    expect(vault.account!.email, 'new@example.test');
    await leave(tester, vault);
  });

  testApp('deleting needs the password and the word, says the date, and can be taken back', (tester) async {
    final vault = await openAccount(tester);
    await tap(tester, 'openDeleteAccount');
    await tester.until(() => shown('deleteAccount'), 'the page');
    expect(find.text(t.deleteAccountVaultStays), findsOneWidget);
    expect(find.text(t.deleteAccountGrace(7)), findsOneWidget);
    expect(shown('backupExport'), isTrue);
    expect(shown('backupImport'), isFalse);
    expect(enabled(tester, 'deleteAccount'), isFalse);
    await type(tester, 'ownerPassword', 'not-the-password');
    expect(enabled(tester, 'deleteAccount'), isFalse);
    await type(tester, 'deleteWord', 'delete');
    expect(enabled(tester, 'deleteAccount'), isTrue);
    await tap(tester, 'deleteAccount');
    await say(tester, t.errorWrongMasterPassword);
    expect(server.eraseAt, isNull);

    await type(tester, 'ownerPassword', password);
    await tap(tester, 'deleteAccount');
    await tester.until(() => shown('keepAccount'), 'the scheduled deletion');
    expect(server.eraseAt, isNotNull);
    expect(vault.hosts.single.name, 'Database');
    expect(shown('openDeleteAccount'), isFalse);
    expect(shown('syncNow'), isFalse);

    final id = vault.account!.deviceId;
    await keep(tester);
    await tester.until(() => shown('syncNow') && shown('openDeleteAccount'), 'the kept account');
    expect(server.eraseAt, isNull);
    expect(vault.account!.deviceId, id);
    await leave(tester, vault);
  });

  testApp('less time than the page said deletes nothing until it is read and confirmed again', (tester) async {
    final vault = await openAccount(tester);
    await tap(tester, 'openDeleteAccount');
    await tester.until(() => find.text(t.deleteAccountGrace(7)).evaluate().isNotEmpty, 'the days');
    await type(tester, 'ownerPassword', password);
    await type(tester, 'deleteWord', 'DELETE');
    server
      ..deletionDays = 0
      ..losesAnswersOf.add('/api/account');
    await tap(tester, 'deleteAccount');
    await say(tester, t.errorDeletionDaysChanged);
    expect(server.account, isNotNull);
    expect(find.text(t.deleteAccountAtOnce), findsOneWidget);
    expect(enabled(tester, 'deleteAccount'), isFalse);
    await type(tester, 'deleteWord', 'DELETE');
    await tap(tester, 'deleteAccount');
    await say(tester, t.accountDeleted);
    expect(vault.account, isNull);
    await leave(tester, vault);
  });

  testApp('a refusal after an unanswered deletion is not taken for a deleted account', (tester) async {
    server.deletionDays = 0;
    final vault = await openAccount(tester);
    await tap(tester, 'openDeleteAccount');
    await type(tester, 'ownerPassword', password);
    await type(tester, 'deleteWord', 'DELETE');
    server.offline = true;
    await tap(tester, 'deleteAccount');
    await say(tester, t.deleteUnanswered);
    server
      ..offline = false
      ..expireToken(vault.account!.deviceId);
    await tap(tester, 'deleteAccount');
    await say(tester, t.errorSyncFailed);
    expect(find.text(t.accountDeleted), findsNothing);
    expect(vault.account, isNotNull);
    expect(server.account, isNotNull);
    await leave(tester, vault);
  });

  testApp('after the deletion date a signed-out device can sign in again or leave, and the vault stays', (
    tester,
  ) async {
    final vault = await openAccount(tester);
    server
      ..account = null
      ..tokens.clear();
    await tester.untilDone(
      () => vault.updateAccount(vault.account!.withEraseAt(DateTime.now().subtract(const Duration(hours: 1)))),
      'the date to be saved',
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tap(tester, 'openSync');
    await tester.until(() => shown('signInAgain'), 'the signed-out state');
    expect(find.textContaining('This account was set to be deleted on'), findsOneWidget);
    await tap(tester, 'signInAgain');
    await type(tester, 'signInAgainPassword', password);
    await tap(tester, 'masterPasswordContinue');
    await say(tester, t.errorAccountRefused(email));
    await tap(tester, 'signOutOfSync');
    await tap(tester, 'signOutConfirm');
    await tester.until(() => shown('syncAddress'), 'the sign-in form');
    expect(vault.account, isNull);
    expect(vault.hosts.single.name, 'Database');
    await leave(tester, vault);
  });

  Future<PersonalVault> openDeleted(WidgetTester tester) async {
    final vault = (await tester.runAsync(() async {
      final (a, _) = await registered();
      await a.accounts.deleteAccount(password: password, shownDays: server.deletionDays);
      return a.handOver();
    }))!;
    await start(tester, vault);
    await tap(tester, 'openSync');
    return vault;
  }

  testApp('keeping the account asks for a right code, and survives a lost answer', (tester) async {
    final vault = await openDeleted(tester);
    server.totpEnabled = true;
    await keep(tester);
    await type(tester, 'totpCode', otherCode(server.totpCode));
    await tap(tester, 'totpCodeContinue');
    await say(tester, t.errorInvalidTotp);
    expect(server.eraseAt, isNotNull);

    server
      ..totpEnabled = false
      ..losesAnswersOf.add('/api/account/restore');
    final answer = Completer<void>();
    server.duringAnswer = () => answer.future;
    await keep(tester);
    expect(enabled(tester, 'keepAccount'), isFalse);
    answer.complete();
    server.duringAnswer = null;
    await say(tester, t.errorUnreachable);
    expect(server.eraseAt, isNull);

    server.losesAnswersOf.clear();
    await keep(tester);
    await say(tester, t.accountKept);
    await tester.until(() => shown('syncNow'), 'the kept account');
    expect(vault.account!.eraseAt, isNull);
    await leave(tester, vault);
  });

  testApp('a device signed out while the account was kept elsewhere is told both', (tester) async {
    final vault = await openDeleted(tester);
    server
      ..eraseAt = null
      ..expireToken(vault.account!.deviceId);
    await keep(tester);
    await tester.until(() => shown('signInAgain'), 'the signed-out state');
    await say(tester, t.accountKept);
    await leave(tester, vault);
  });

  testApp('an address changed elsewhere is named when the server refuses the password', (tester) async {
    final vault = await openDeleted(tester);
    server.account!['email'] = 'new@example.test';
    await keep(tester);
    await say(tester, t.errorAccountRefused(email));
    await leave(tester, vault);
  });

  testApp('a server that requires two-factor sign-in leads into its setup and syncs on', (tester) async {
    server.totpRequired = true;
    final vault = await openAccount(tester, syncs: false);
    final token = vault.account!.token;
    await say(tester, t.problemTwoFactorRequired);
    await tester.until(() => shown('openDeleteAccount'), 'the account');
    expect(shown('openNewRecoveryKey') || shown('openChangeEmail') || shown('signInAgain'), isFalse);
    final answer = Completer<void>();
    server.duringAnswer = () => answer.future;
    await tap(tester, 'setUpTwoFactor');
    expect(enabled(tester, 'setUpTwoFactor'), isFalse);
    server.duringAnswer = null;
    answer.complete();
    await tester.until(() => shown('totpQr'), 'the setup');
    expect(find.text(t.totpSetupRequired), findsOneWidget);
    server.losesAnswersOf.add('/api/account/totp/confirm');
    await type(tester, 'totpCode', server.totpCode);
    await tap(tester, 'totpConfirm');
    await tester.until(() => shown('totpSetupError'), 'the lost answer');
    server.losesAnswersOf.clear();
    await tap(tester, 'totpConfirm');
    await say(tester, t.syncedJustNow);
    expect(vault.account!.token == token, isTrue);

    await tester.until(() => shown('openNewRecoveryKey'), 'the actions');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tap(tester, 'placeSettings');
    await tap(tester, 'settings-security');
    await tester.until(() => shown('totpRequiredHere'), 'the reason');
    expect(shown('totpTurnOff') || shown('totpTurnOn'), isFalse);
    await leave(tester, vault);
  });

  testApp('the time left before two-factor sign-in is required is shown', (tester) async {
    server
      ..totpRequired = true
      ..totpDue = DateTime.now().add(const Duration(days: 3, hours: 2));
    final vault = await openAccount(tester);
    await tester.until(() => shown('twoFactorDue'), 'the notice');
    expect(find.textContaining('3 days are left'), findsOneWidget);
    expect(shown('syncNow') && shown('openNewRecoveryKey'), isTrue);
    await leave(tester, vault);
  });

  testApp('Settings marks the account while a device waits for approval', (tester) async {
    final vault = await openAccount(tester);
    server.devices['phone'] = {'id': 'phone', 'name': 'Phone', 'status': 'pending', 'token': testSecret()};
    Future<void> goBack() async {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }

    bool marked() => tester.widget<Badge>(keyed('mark-account')).isLabelVisible;
    await goBack();
    await tap(tester, 'placeSettings');
    expect(marked(), isFalse);
    await tap(tester, 'settings-account');
    await tester.until(() => shown('approve-phone'), 'the waiting device');
    await goBack();
    expect(marked(), isTrue);
    await tap(tester, 'settings-account');
    await tap(tester, 'approve-phone');
    await tester.until(() => shown('totpCode'), 'the question for the code');
    await tester.enterText(keyed('totpCode'), server.approvalCode);
    await tap(tester, 'totpCodeContinue');
    await tester.until(() => !shown('approve-phone'), 'the approval');
    await goBack();
    expect(marked(), isFalse);
    await leave(tester, vault);
  });

  testApp('the time left is not shown once the server stopped the sync', (tester) async {
    server
      ..totpRequired = true
      ..dueByServerClock = true
      ..totpDue = DateTime.now().add(const Duration(hours: 2));
    final vault = await openAccount(tester, syncs: false);
    await say(tester, t.problemTwoFactorRequired);
    await tester.until(() => shown('openDeleteAccount'), 'the account');
    expect(shown('twoFactorDue'), isFalse);
    expect(keyed('setUpTwoFactor'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tap(tester, 'placeSettings');
    await tap(tester, 'settings-security');
    await tester.until(() => shown('totpTurnOn'), 'the two-factor row');
    expect(find.byIcon(Icons.schedule_rounded), findsNothing);
    await leave(tester, vault);
  });

  testApp('a two-factor setup that ended on the server is not taken for a finished one', (tester) async {
    server.totpRequired = true;
    final vault = await openAccount(tester, syncs: false);
    await tap(tester, 'setUpTwoFactor');
    await type(tester, 'totpCode', server.totpCode);
    server.offline = true;
    await tap(tester, 'totpConfirm');
    await tester.until(() => shown('totpSetupError'), 'the missing connection');
    server
      ..offline = false
      ..totpPending = false;
    await tap(tester, 'totpConfirm');
    await say(tester, t.errorTotpSetupOver);
    expect(find.text(t.totpTurnedOn), findsNothing);
    await leave(tester, vault);
  });

  testApp('an older server shows none of the new actions', (tester) async {
    server.older = true;
    final vault = await openAccount(tester);
    await say(tester, 'This device');
    for (final key in ['openChangeEmail', 'openNewRecoveryKey', 'openDeleteAccount', 'twoFactorDue']) {
      expect(shown(key), isFalse, reason: key);
    }
    expect(find.text(t.accountActionsTitle), findsNothing);
    await leave(tester, vault);
  });

  testApp('an older server approves a device without a code', (tester) async {
    server.older = true;
    final vault = await openAccount(tester);
    server.devices['phone'] = {'id': 'phone', 'name': 'Phone', 'status': 'pending', 'token': testSecret()};
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tap(tester, 'placeSettings');
    await tap(tester, 'settings-account');
    await tap(tester, 'approve-phone');
    await tester.until(() => server.devices['phone']!['status'] == 'active', 'the approval');
    expect(shown('totpCode'), isFalse);
    await leave(tester, vault);
  });

  testApp('a new device signing in to an account being deleted is asked whether to keep it', (tester) async {
    final fresh = (await tester.runAsync(() async {
      final (a, _) = await registered();
      await a.accounts.deleteAccount(password: password, shownDays: server.deletionDays);
      return (await Device('fresh').load()).handOver();
    }))!;
    server.totpEnabled = true;
    await start(tester, fresh);
    await tap(tester, 'connectServer');
    await tester.pumpAndSettle();
    await chooseOnServer(tester, 'chooseSignIn', address: address);
    await type(tester, 'syncEmail', email);
    await type(tester, 'syncPassword', password);

    await tap(tester, 'syncSignIn');
    await type(tester, 'totpCode', server.totpCode);
    await tap(tester, 'totpCodeContinue');
    await tester.until(() => shown('keepAccountConfirm'), 'the question');
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.cancel));
    await tester.until(() => shown('syncError'), 'the refusal');
    expect(server.eraseAt, isNotNull);

    await tap(tester, 'syncSignIn');
    await type(tester, 'totpCode', server.totpCode);
    await tap(tester, 'totpCodeContinue');
    await tap(tester, 'keepAccountConfirm');
    await say(tester, t.pendingTitle);
    expect(server.eraseAt, isNull);
    await leave(tester, fresh);
  });

  testApp('recovery asks before it keeps an account that is being deleted', (tester) async {
    late String key;
    final vault = (await tester.runAsync(() async {
      final (a, rk) = await registered();
      key = rk;
      await a.accounts.deleteAccount(password: password, shownDays: server.deletionDays);
      return a.handOver();
    }))!;
    vault.lock();
    await start(tester, vault);
    await tap(tester, 'forgotPassword');
    await type(tester, 'recoverAddress', address);
    await type(tester, 'recoverEmail', email);
    await type(tester, 'recoverKey', key);
    await type(tester, 'newPassword', newPassword);
    await type(tester, 'newPasswordConfirm', newPassword);
    await tap(tester, 'recover');
    await tester.until(() => shown('keepAccountConfirm'), 'the question');
    expect(server.passwordChanges, 0);
    await tap(tester, 'keepAccountConfirm');
    await tester.until(() => vault.status == VaultStatus.unlocked, 'the vault');
    expect(server.eraseAt, isNull);
    await leave(tester, vault);
  });

  testApp('without a connection nothing is sent and the page says so', (tester) async {
    final vault = await openAccount(tester);
    server.offline = true;
    await tap(tester, 'openDeleteAccount');
    await type(tester, 'ownerPassword', password);
    await type(tester, 'deleteWord', 'DELETE');
    await tap(tester, 'deleteAccount');
    await say(tester, t.deleteUnanswered);
    server.offline = false;
    await tap(tester, 'deleteAccount');
    await tester.until(() => shown('keepAccount'), 'the scheduled deletion');
    await leave(tester, vault);
  });
}
