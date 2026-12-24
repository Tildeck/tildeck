import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../sync/account_service.dart';
import '../sync/sync_server.dart';
import 'account_page.dart';
import 'two_factor.dart';

Future<bool> askToKeepAccount(BuildContext context, DateTime eraseAt, {bool recovering = false}) async {
  if (!context.mounted) return false;
  final keep = await showDialog<bool>(
    context: context,
    builder: (context) {
      final t = AppLocalizations.of(context);
      final date = momentText(t, eraseAt);
      return AlertDialog(
        title: Text(t.keepAccountTitle),
        content: SizedBox(
          width: 420,
          child: Text(recovering ? t.keepAccountRecoverBody(date) : t.keepAccountBody(date)),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t.cancel)),
          FilledButton(
            key: const ValueKey('keepAccountConfirm'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(t.keepAccount),
          ),
        ],
      );
    },
  );
  return keep ?? false;
}

Future<PendingDevice?> signInOrKeepAccount(
  BuildContext context,
  AccountService accounts, {
  required String address,
  required String email,
  required String password,
  required String deviceName,
}) => withSecondFactor(context, (code) async {
  Future<PendingDevice?> signIn(String? code, {required bool restore}) => accounts.signIn(
    address: address,
    email: email,
    password: password,
    deviceName: deviceName,
    totpCode: code,
    restore: restore,
  );
  try {
    return await signIn(code, restore: false);
  } on DeletionScheduled catch (e) {
    if (!context.mounted || !await askToKeepAccount(context, e.eraseAt)) rethrow;
    try {
      return await signIn(code, restore: true);
    } on SyncFailure catch (e) {
      if (e.code != 'invalid_totp' || !context.mounted) rethrow;
      final fresh = await askTotpCode(context);
      if (fresh == null) rethrow;
      return signIn(fresh, restore: true);
    }
  }
});
