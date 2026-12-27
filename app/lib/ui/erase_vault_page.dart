import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../platform/biometric.dart';
import '../sync/sync_server.dart';
import '../theme.dart';
import '../vault/biometric_unlock.dart';
import '../vault/device_keys.dart';
import '../vault/vault.dart';
import 'account_page.dart';
import 'choice_card.dart';
import 'password_pages.dart';
import 'vault_screen.dart';

class EraseVaultPage extends StatefulWidget {
  const EraseVaultPage({super.key, required this.vault, this.sync, this.biometrics});

  final PersonalVault vault;
  final SyncServices? sync;
  final BiometricUnlock? biometrics;

  @override
  State<EraseVaultPage> createState() => _EraseVaultPageState();
}

class _EraseVaultPageState extends State<EraseVaultPage> {
  final _word = TextEditingController();
  late final bool _hasAccount = widget.vault.hasAccount;
  late final int _unsent = widget.vault.waitingChanges;
  int? _deviceKeys;
  bool _hasSharedVaults = false;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    DeviceKeys.of(widget.vault).countHere().then((count) {
      if (mounted) setState(() => _deviceKeys = count);
    }).ignore();
    widget.sync?.teams?.hasCopies.then((has) {
      if (mounted) setState(() => _hasSharedVaults = has);
    }).ignore();
  }

  @override
  void dispose() {
    _word.dispose();
    super.dispose();
  }

  Future<void> _erase() async {
    if (_busy) return;
    final t = AppLocalizations.of(context);
    final vault = widget.vault;
    final account = vault.account;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await DeviceKeys.of(vault).destroyAll();
      if (vault.biometricEnabled) await widget.biometrics?.disable();
      await vault.erase();
      if (account != null) {
        widget.sync?.engine
            .serverFor(account.server)
            .revoke(account.token, account.deviceId)
            .onError<SyncFailure>((_, _) {})
            .ignore();
      }
    } on BiometricException {
      if (mounted) setState(() => _error = t.deviceKeyUnavailable);
    } catch (_) {
      if (mounted) setState(() => _error = t.eraseFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final body = _hasAccount ? t.eraseSyncedBody : t.eraseLocalBody;
    return PasswordScreen(
      title: t.eraseVaultTitle,
      intro: body,
      children: [
        if (_hasAccount && _unsent > 0) ...[
          NoticeBox(icon: Icons.warning_amber_rounded, color: c.danger, text: t.eraseUnsynced(_unsent)),
          const SizedBox(height: 16),
        ],
        if (_deviceKeys case final count? when count > 0) ...[
          NoticeBox(
            key: const ValueKey('eraseDeviceKeys'),
            icon: Icons.warning_amber_rounded,
            color: c.danger,
            text: t.eraseDeviceKeys(count),
          ),
          const SizedBox(height: 16),
        ],
        if (_hasAccount && widget.vault.account == null) ...[
          Text(t.eraseDeviceStays, style: TextStyle(color: c.muted, height: 1.5)),
          const SizedBox(height: 16),
        ],
        Text(t.eraseLogsToo, style: TextStyle(color: c.muted, height: 1.5)),
        if (_hasSharedVaults) ...[
          const SizedBox(height: 16),
          Text(
            t.teamNoticeEraseToo,
            key: const ValueKey('eraseSharedVaults'),
            style: TextStyle(color: c.muted, height: 1.5),
          ),
        ],
        const SizedBox(height: 16),
        TextField(
          key: const ValueKey('eraseWord'),
          controller: _word,
          enabled: !_busy,
          autocorrect: false,
          enableSuggestions: false,
          textCapitalization: TextCapitalization.characters,
          decoration: InputDecoration(labelText: t.eraseConfirmLabel(t.eraseConfirmWord)),
        ),
        ErrorLine(_error, key: const ValueKey('eraseError')),
        const SizedBox(height: 20),
        ListenableBuilder(
          listenable: _word,
          builder: (context, _) {
            final typed = _word.text.trim().toUpperCase() == t.eraseConfirmWord;
            return FilledButton(
              key: const ValueKey('eraseVault'),
              style: FilledButton.styleFrom(backgroundColor: c.danger, foregroundColor: c.page),
              onPressed: typed && !_busy && _deviceKeys != null ? _erase : null,
              child: Text(_busy ? t.working : t.eraseButton),
            );
          },
        ),
      ],
    );
  }
}

class ForgotPasswordPage extends StatelessWidget {
  const ForgotPasswordPage({super.key, required this.vault, this.sync, this.biometrics});

  final PersonalVault vault;
  final SyncServices? sync;
  final BiometricUnlock? biometrics;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final sync = this.sync;
    void open(Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
    return PasswordScreen(
      title: t.forgotPassword,
      intro: t.forgotLocalIntro,
      children: [
        if (sync != null)
          ChoiceCard(
            key: const ValueKey('haveRecoveryKey'),
            icon: Icons.key_rounded,
            title: t.forgotHaveKey,
            help: t.forgotHaveKeyHelp,
            onTap: () => open(RecoveryPage(services: sync)),
          ),
        ChoiceCard(
          key: const ValueKey('openErase'),
          icon: Icons.delete_forever_outlined,
          color: context.colors.danger,
          title: t.eraseVaultTitle,
          help: t.eraseVaultHelp,
          onTap: () => open(EraseVaultPage(vault: vault, sync: sync, biometrics: biometrics)),
        ),
      ],
    );
  }
}
