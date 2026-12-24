import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../sync/sync_server.dart';
import 'account_page.dart';
import 'password_pages.dart';
import 'two_factor.dart';
import 'vault_screen.dart';

class NewRecoveryKeyPage extends StatefulWidget {
  const NewRecoveryKeyPage({super.key, required this.services});

  final SyncServices services;

  @override
  State<NewRecoveryKeyPage> createState() => _NewRecoveryKeyPageState();
}

class _NewRecoveryKeyPageState extends State<NewRecoveryKeyPage> {
  final _form = GlobalKey<FormState>();
  final _password = TextEditingController();
  String? _newKey;
  bool _busy = false;
  bool _unanswered = false;
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _show() async {
    if (_busy || !_form.currentState!.validate()) return;
    final t = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final key = await widget.services.accounts.newRecoveryKey(_password.text);
      if (mounted) setState(() => _newKey = key);
    } catch (e) {
      if (mounted) setState(() => _error = accountErrorText(t, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _replace() async {
    final key = _newKey;
    if (_busy || key == null) return;
    final t = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    void say(String text) => messenger.showSnackBar(SnackBar(content: Text(text)));
    setState(() {
      _busy = true;
      _error = null;
    });
    final password = _password.text;
    try {
      await withSecondFactor(
        context,
        (code) => widget.services.accounts.replaceRecoveryKey(password: password, recoveryKey: key, totpCode: code),
      );
      say(t.recoveryKeyReplaced);
      if (mounted) Navigator.of(context).maybePop();
    } catch (e) {
      final unanswered = e is SyncFailure && e.unreachable;
      _unanswered = _unanswered || unanswered;
      if (_left) return say(_leavingText(t));
      setState(
        () => _error = unanswered
            ? t.recoveryKeyUnknown
            : '${accountErrorText(t, e)} ${_unanswered ? t.recoveryKeyUnknown : t.recoveryKeyUnchanged}',
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool get _left => !mounted || !(ModalRoute.of(context)?.isActive ?? false);

  String _leavingText(AppLocalizations t) => _unanswered ? t.recoveryKeyUnknownLeft : t.recoveryKeyUnchanged;

  void _onLeft(bool left, Object? _) {
    if (!left || _newKey == null || _busy) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_leavingText(AppLocalizations.of(context)))));
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final newKey = _newKey;
    if (newKey != null) {
      return PopScope(
        onPopInvokedWithResult: _onLeft,
        child: PasswordFrame(
          child: RecoveryKeyView(
            recoveryKey: newKey,
            intro: t.newRecoveryKeySave,
            action: t.newRecoveryKeyReplace,
            busy: _busy,
            error: _error,
            onDone: _replace,
            onBack: () => Navigator.of(context).maybePop(),
            back: t.cancel,
          ),
        ),
      );
    }
    return PasswordScreen(
      title: t.newRecoveryKeyTitle,
      intro: t.newRecoveryKeyIntro,
      children: [
        Form(
          key: _form,
          child: TextFormField(
            key: const ValueKey('ownerPassword'),
            controller: _password,
            obscureText: true,
            autofocus: true,
            textDirection: TextDirection.ltr,
            enabled: !_busy,
            onFieldSubmitted: (_) => _show(),
            decoration: InputDecoration(labelText: t.masterPasswordLabel),
            validator: (v) => (v ?? '').isEmpty ? t.fieldRequired : null,
          ),
        ),
        ErrorLine(_error, key: const ValueKey('passwordError')),
        const SizedBox(height: 20),
        FilledButton(
          key: const ValueKey('showNewRecoveryKey'),
          onPressed: _busy ? null : _show,
          child: Text(_busy ? t.working : t.newRecoveryKeyShow),
        ),
      ],
    );
  }
}
