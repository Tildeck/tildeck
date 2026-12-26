import 'dart:io';

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../platform/biometric.dart';
import '../theme.dart';
import '../vault/biometric_unlock.dart';

String waysToUnlock(AppLocalizations t, {required bool screenLock}) => Platform.isWindows
    ? t.unlockWindowsHello
    : screenLock
    ? t.unlockScreenLock
    : t.unlockBiometric;

class BiometricSettings extends StatefulWidget {
  const BiometricSettings({super.key, required this.biometrics});

  final BiometricUnlock biometrics;

  @override
  State<BiometricSettings> createState() => _BiometricSettingsState();
}

class _BiometricSettingsState extends State<BiometricSettings> {
  UnlockSupport _support = UnlockSupport.none;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.biometrics.support().then((support) {
      if (mounted) setState(() => _support = support);
    });
  }

  Future<void> _set(bool on) async {
    final t = AppLocalizations.of(context);
    final biometrics = widget.biometrics;
    setState(() => _error = null);
    if (!on) {
      setState(() => _busy = true);
      try {
        await biometrics.disable();
      } on FileSystemException {
        if (mounted) setState(() => _error = t.settingsNotSaved);
      } finally {
        if (mounted) setState(() => _busy = false);
      }
      return;
    }
    final screenLock = _support == UnlockSupport.screenLock;
    final title = screenLock ? t.unlockScreenLockEnable : t.biometricEnableTitle;
    final password = await showDialog<String>(
      context: context,
      builder: (_) => _MasterPasswordDialog(title: title),
    );
    if (password == null || password.isEmpty || !mounted) return;
    setState(() => _busy = true);
    try {
      final text = BiometricPromptText(title: title, subtitle: t.biometricPromptSubtitle, cancel: t.cancel);
      final ok = await biometrics.enable(password, text);
      if (mounted) setState(() => _error = ok ? null : t.wrongPassword);
    } on FileSystemException {
      if (mounted) setState(() => _error = t.settingsNotSaved);
    } catch (e) {
      final quiet =
          e is BiometricException &&
          (e.failure == BiometricFailure.cancelled || e.failure == BiometricFailure.interrupted);
      if (mounted && !quiet) setState(() => _error = screenLock ? t.screenLockFailed : t.biometricFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_support == UnlockSupport.none) return const SizedBox.shrink();
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return ListenableBuilder(
      listenable: widget.biometrics.vault,
      builder: (context, _) {
        final vault = widget.biometrics.vault;
        final offersScreenLock = _support == UnlockSupport.screenLock;
        final screenLock = vault.biometricEnabled ? vault.biometricTakesScreenLock : offersScreenLock;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SwitchListTile(
              key: const ValueKey('biometricSwitch'),
              contentPadding: EdgeInsets.zero,
              value: vault.biometricEnabled,
              onChanged: _busy ? null : _set,
              title: Text(
                waysToUnlock(t, screenLock: screenLock),
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              subtitle: Text(
                screenLock ? t.unlockScreenLockHelp : t.biometricSettingHelp,
                style: TextStyle(color: c.muted, fontSize: 13),
              ),
            ),
            if (offersScreenLock && !screenLock)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  t.biometricOnlyHint,
                  key: const ValueKey('biometricOnlyHint'),
                  style: const TextStyle(fontSize: 13),
                ),
              ),
            if (_error != null)
              Text(
                _error!,
                key: const ValueKey('biometricError'),
                style: TextStyle(color: c.danger),
              ),
          ],
        );
      },
    );
  }
}

class _MasterPasswordDialog extends StatefulWidget {
  const _MasterPasswordDialog({required this.title});

  final String title;

  @override
  State<_MasterPasswordDialog> createState() => _MasterPasswordDialogState();
}

class _MasterPasswordDialogState extends State<_MasterPasswordDialog> {
  final _password = TextEditingController();

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(t.biometricEnableBody),
            const SizedBox(height: 14),
            TextField(
              key: const ValueKey('biometricPassword'),
              controller: _password,
              obscureText: true,
              autofocus: true,
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(labelText: t.masterPasswordLabel),
              onSubmitted: (_) => Navigator.pop(context, _password.text),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(
          key: const ValueKey('biometricConfirm'),
          onPressed: () => Navigator.pop(context, _password.text),
          child: Text(t.continueButton),
        ),
      ],
    );
  }
}
