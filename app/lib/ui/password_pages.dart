import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../server_check.dart';
import '../sync/account_service.dart';
import '../theme.dart';
import '../vault/vault.dart';
import 'account_page.dart';
import 'choice_card.dart';
import 'keep_account.dart';
import 'new_password_fields.dart';
import 'two_factor.dart';
import 'vault_screen.dart';

/// The frame of the password screens: a title, an intro, and a form.
class PasswordScreen extends StatelessWidget {
  const PasswordScreen({super.key, required this.title, required this.intro, required this.children});

  final String title;
  final String intro;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    return PasswordFrame(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: text.headlineMedium?.copyWith(fontWeight: FontWeight.w800, height: 1.15)),
          const SizedBox(height: 10),
          Text(intro, style: text.bodyLarge?.copyWith(color: c.muted, height: 1.5)),
          const SizedBox(height: 28),
          ...children,
        ],
      ),
    );
  }
}

class PasswordFrame extends StatelessWidget {
  const PasswordFrame({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(24, 32, 24, 32), child: child),
        ),
      ),
    ),
  );
}

/// Changes the master password. The vault and its records stay as they
/// are; only the password that opens the vault changes.
class ChangePasswordPage extends StatefulWidget {
  const ChangePasswordPage({super.key, required this.services});

  final SyncServices services;

  @override
  State<ChangePasswordPage> createState() => _ChangePasswordPageState();
}

class _ChangePasswordPageState extends State<ChangePasswordPage> {
  final _form = GlobalKey<FormState>();
  final _current = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _signOutOthers = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _current.dispose();
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || !_form.currentState!.validate()) return;
    final t = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await withSecondFactor(
        context,
        (code) => widget.services.accounts.changePassword(
          current: _current.text,
          newPassword: _password.text,
          signOutOtherDevices: _signOutOthers,
          totpCode: code,
        ),
      );
      messenger.showSnackBar(SnackBar(content: Text(t.passwordChanged)));
      navigator.maybePop();
    } catch (e) {
      if (mounted) setState(() => _error = accountErrorText(t, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final signedIn = widget.services.vault.account != null;
    return PasswordScreen(
      title: t.changePasswordTitle,
      intro: t.changePasswordIntro,
      children: [
        Form(
          key: _form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFormField(
                key: const ValueKey('currentPassword'),
                controller: _current,
                obscureText: true,
                autofocus: true,
                textDirection: TextDirection.ltr,
                enabled: !_busy,
                decoration: InputDecoration(labelText: t.currentPasswordLabel),
                validator: (v) => (v ?? '').isEmpty ? t.fieldRequired : null,
              ),
              const SizedBox(height: 14),
              NewPasswordFields(
                password: _password,
                confirm: _confirm,
                common: widget.services.commonPasswords,
                enabled: !_busy,
              ),
              if (signedIn) ...[
                const SizedBox(height: 8),
                CheckboxListTile(
                  key: const ValueKey('signOutOthers'),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _signOutOthers,
                  onChanged: _busy ? null : (v) => setState(() => _signOutOthers = v ?? true),
                  title: Text(t.signOutOthers),
                  subtitle: Text(t.signOutOthersHelp),
                ),
              ],
            ],
          ),
        ),
        ErrorLine(_error, key: const ValueKey('passwordError')),
        const SizedBox(height: 20),
        FilledButton(
          key: const ValueKey('changePassword'),
          onPressed: _busy ? null : _submit,
          child: Text(_busy ? t.working : t.changePasswordButton),
        ),
      ],
    );
  }
}

/// Sets a new master password with the recovery key. Opened from the
/// unlock screen or from sign-in; closes itself once the vault is open.
class RecoveryPage extends StatefulWidget {
  const RecoveryPage({super.key, required this.services, this.erasePage});

  final SyncServices services;

  final WidgetBuilder? erasePage;

  @override
  State<RecoveryPage> createState() => _RecoveryPageState();
}

class _RecoveryPageState extends State<RecoveryPage> {
  final _form = GlobalKey<FormState>();
  final _address = TextEditingController();
  final _email = TextEditingController();
  final _key = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  final _deviceName = TextEditingController(text: AccountService.defaultDeviceName());
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    for (final c in [_address, _email, _key, _password, _confirm, _deviceName]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || !_form.currentState!.validate()) return;
    final t = AppLocalizations.of(context);
    final navigator = Navigator.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final s = widget.services;
      final check = await s.checker.check(_address.text);
      if (check is ServerFailed) throw check;
      final address = ServerChecker.parseAddress(_address.text).toString();
      if (!mounted) return;
      await withSecondFactor(
        context,
        (code) => s.accounts.recover(
          address: address,
          email: _email.text.trim(),
          recoveryKey: _key.text,
          newPassword: _password.text,
          deviceName: _deviceName.text.trim(),
          keepAccount: (eraseAt) => askToKeepAccount(context, eraseAt, recovering: true),
          totpCode: code,
        ),
      );
      s.engine.sync();
      if (mounted) await offerRequiredTwoFactor(context, s);
      if (s.vault.status == VaultStatus.unlocked) navigator.popUntil((route) => route.isFirst);
    } catch (e) {
      if (mounted) setState(() => _error = accountErrorText(t, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    String? required(String? v) => (v ?? '').trim().isEmpty ? t.fieldRequired : null;
    return PasswordScreen(
      title: t.recoverTitle,
      intro: t.recoverIntro,
      children: [
        Form(
          key: _form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFormField(
                key: const ValueKey('recoverAddress'),
                controller: _address,
                textDirection: TextDirection.ltr,
                keyboardType: TextInputType.url,
                autocorrect: false,
                enabled: !_busy,
                validator: required,
                decoration: InputDecoration(labelText: t.serverAddressLabel, hintText: t.serverAddressHint),
              ),
              const SizedBox(height: 14),
              TextFormField(
                key: const ValueKey('recoverEmail'),
                controller: _email,
                textDirection: TextDirection.ltr,
                keyboardType: TextInputType.emailAddress,
                autocorrect: false,
                enabled: !_busy,
                validator: required,
                decoration: InputDecoration(labelText: t.emailLabel),
              ),
              const SizedBox(height: 14),
              TextFormField(
                key: const ValueKey('recoverKey'),
                controller: _key,
                textDirection: TextDirection.ltr,
                autocorrect: false,
                enabled: !_busy,
                minLines: 2,
                maxLines: 3,
                style: const TextStyle(fontFamily: 'JetBrainsMono'),
                validator: required,
                decoration: InputDecoration(labelText: t.recoveryKeyLabel),
              ),
              const SizedBox(height: 14),
              NewPasswordFields(
                password: _password,
                confirm: _confirm,
                common: widget.services.commonPasswords,
                enabled: !_busy,
              ),
              const SizedBox(height: 14),
              TextFormField(
                key: const ValueKey('recoverDeviceName'),
                controller: _deviceName,
                enabled: !_busy,
                maxLength: 100,
                validator: required,
                decoration: InputDecoration(labelText: t.deviceNameLabel),
              ),
            ],
          ),
        ),
        ErrorLine(_error, key: const ValueKey('passwordError')),
        const SizedBox(height: 20),
        FilledButton(
          key: const ValueKey('recover'),
          onPressed: _busy ? null : _submit,
          child: Text(_busy ? t.working : t.recoverButton),
        ),
        if (widget.erasePage != null) ...[
          const SizedBox(height: 28),
          ChoiceCard(
            key: const ValueKey('openErase'),
            icon: Icons.delete_forever_outlined,
            color: context.colors.danger,
            title: t.eraseVaultTitle,
            help: t.eraseVaultHelp,
            onTap: _busy ? null : () => Navigator.of(context).push(MaterialPageRoute<void>(builder: widget.erasePage!)),
          ),
        ],
      ],
    );
  }
}
