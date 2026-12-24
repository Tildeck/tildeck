import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/local_files.dart';
import '../sync/sync_server.dart';
import '../theme.dart';
import 'account_page.dart';
import 'backup_page.dart';
import 'password_pages.dart';
import 'two_factor.dart';
import 'vault_screen.dart';

class DeleteAccountPage extends StatefulWidget {
  const DeleteAccountPage({super.key, required this.services, required this.days, this.files = const DeviceFiles()});

  final SyncServices services;
  final int days;
  final LocalFiles files;

  @override
  State<DeleteAccountPage> createState() => _DeleteAccountPageState();
}

class _DeleteAccountPageState extends State<DeleteAccountPage> {
  late final _account = widget.services.vault.account!;
  final _password = TextEditingController();
  final _word = TextEditingController();
  late int _days = widget.days;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    _word.dispose();
    super.dispose();
  }

  Future<void> _delete() async {
    if (_busy) return;
    final t = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final accounts = widget.services.accounts;
    final password = _password.text;
    void done(DateTime? eraseAt) {
      final said = eraseAt == null ? t.accountDeleted : t.accountDeletionSet(momentText(t, eraseAt));
      messenger.showSnackBar(SnackBar(content: Text(said)));
      if (mounted) Navigator.of(context).maybePop();
    }

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      done(
        await withSecondFactor(
          context,
          (code) => accounts.deleteAccount(password: password, shownDays: _days, totpCode: code),
        ),
      );
    } catch (e) {
      if (e is SyncFailure && e.code == 'deletion_days_changed') await _readDays();
      final unanswered = e is SyncFailure && e.unreachable;
      if (mounted) setState(() => _error = unanswered ? t.deleteUnanswered : accountErrorText(t, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _readDays() async {
    final engine = widget.services.engine;
    await engine.loadDetails().catchError((_) {}, test: (e) => e is SyncFailure);
    _days = engine.details?.deletionDays ?? _days;
    _word.clear();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    Widget fact(IconData icon, String text) => Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 22, color: c.muted),
          const SizedBox(width: 14),
          Expanded(child: Text(text, style: const TextStyle(height: 1.45))),
        ],
      ),
    );
    return PasswordScreen(
      title: t.deleteAccountTitle,
      intro: t.deleteAccountIntro(_account.email),
      children: [
        fact(Icons.sync_disabled_rounded, t.deleteAccountStops),
        fact(Icons.cloud_off_rounded, _days == 0 ? t.deleteAccountAtOnce : t.deleteAccountGrace(_days)),
        fact(Icons.lock_outline_rounded, t.deleteAccountVaultStays),
        fact(Icons.key_off_rounded, t.deleteAccountKeyEnds),
        const SizedBox(height: 10),
        Divider(color: c.line),
        const SizedBox(height: 18),
        BackupPanel(vault: widget.services.vault, files: widget.files, saveOnly: true),
        Divider(color: c.line),
        const SizedBox(height: 22),
        TextField(
          key: const ValueKey('ownerPassword'),
          controller: _password,
          obscureText: true,
          textDirection: TextDirection.ltr,
          enabled: !_busy,
          textInputAction: TextInputAction.next,
          decoration: InputDecoration(labelText: t.masterPasswordLabel),
        ),
        const SizedBox(height: 14),
        TextField(
          key: const ValueKey('deleteWord'),
          controller: _word,
          enabled: !_busy,
          autocorrect: false,
          enableSuggestions: false,
          textCapitalization: TextCapitalization.characters,
          decoration: InputDecoration(labelText: t.eraseConfirmLabel(t.deleteConfirmWord)),
        ),
        ErrorLine(_error, key: const ValueKey('passwordError')),
        const SizedBox(height: 20),
        ListenableBuilder(
          listenable: Listenable.merge([_password, _word]),
          builder: (context, _) {
            final sure = _password.text.isNotEmpty && _word.text.trim().toUpperCase() == t.deleteConfirmWord;
            return FilledButton(
              key: const ValueKey('deleteAccount'),
              style: FilledButton.styleFrom(backgroundColor: c.danger, foregroundColor: c.page),
              onPressed: sure && !_busy ? _delete : null,
              child: Text(_busy ? t.working : t.deleteAccountTitle),
            );
          },
        ),
      ],
    );
  }
}
