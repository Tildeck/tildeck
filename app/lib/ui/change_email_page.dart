import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../sync/sync_server.dart';
import 'account_page.dart';
import 'password_pages.dart';
import 'two_factor.dart';
import 'vault_screen.dart';

class ChangeEmailPage extends StatefulWidget {
  const ChangeEmailPage({super.key, required this.services});

  final SyncServices services;

  @override
  State<ChangeEmailPage> createState() => _ChangeEmailPageState();
}

class _ChangeEmailPageState extends State<ChangeEmailPage> {
  final _form = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_busy || !_form.currentState!.validate()) return;
    final t = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final email = _email.text.trim(), password = _password.text;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await withSecondFactor(
        context,
        (code) => widget.services.accounts.changeEmail(password: password, email: email, totpCode: code),
      );
      messenger.showSnackBar(SnackBar(content: Text(t.changeEmailSent(email))));
      if (mounted) Navigator.of(context).maybePop();
    } catch (e) {
      final same = e is SyncFailure && e.code == 'email_taken';
      if (mounted) setState(() => _error = same ? t.errorSameEmail : accountErrorText(t, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    String? required(String? v) => (v ?? '').trim().isEmpty ? t.fieldRequired : null;
    return PasswordScreen(
      title: t.changeEmailTitle,
      intro: t.changeEmailIntro,
      children: [
        Form(
          key: _form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFormField(
                key: const ValueKey('newEmail'),
                controller: _email,
                autofocus: true,
                textDirection: TextDirection.ltr,
                keyboardType: TextInputType.emailAddress,
                textInputAction: TextInputAction.next,
                autocorrect: false,
                enabled: !_busy,
                validator: required,
                decoration: InputDecoration(labelText: t.newEmailLabel),
              ),
              const SizedBox(height: 14),
              TextFormField(
                key: const ValueKey('ownerPassword'),
                controller: _password,
                obscureText: true,
                textDirection: TextDirection.ltr,
                enabled: !_busy,
                validator: required,
                onFieldSubmitted: (_) => _send(),
                decoration: InputDecoration(labelText: t.masterPasswordLabel),
              ),
            ],
          ),
        ),
        ErrorLine(_error, key: const ValueKey('passwordError')),
        const SizedBox(height: 20),
        FilledButton(
          key: const ValueKey('sendEmailLink'),
          onPressed: _busy ? null : _send,
          child: Text(_busy ? t.working : t.changeEmailSend),
        ),
      ],
    );
  }
}
