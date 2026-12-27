import 'package:flutter/material.dart';
import 'package:tildeck_api/api.dart' show TeamPersonStateEnum;

import '../l10n/app_localizations.dart';
import '../sync/sync_server.dart';
import '../teams/shared_team.dart';
import '../theme.dart';
import 'account_page.dart';
import 'backup_page.dart';
import 'file_texts.dart' show joinedNames;
import 'password_pages.dart';
import 'two_factor.dart';
import 'vault_screen.dart';

class DeleteAccountPage extends StatefulWidget {
  const DeleteAccountPage({super.key, required this.services, required this.days});

  final SyncServices services;
  final int days;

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

  List<SharedTeam> get _teams => widget.services.teams?.teams ?? const [];

  static bool _isOnlyOwner(SharedTeam team) =>
      team.isOwner &&
      team.team.owners.every(
        (owner) =>
            owner == team.account ||
            (team.person(owner)?.state ?? TeamPersonStateEnum.active) != TeamPersonStateEnum.active,
      );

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
      if (!mounted) return;
      final failure = e is SyncFailure ? e : null;
      if (failure?.deletionDays case final days?) {
        _days = days;
        _word.clear();
      }
      setState(() => _error = failure?.unreachable ?? false ? t.deleteUnanswered : accountErrorText(t, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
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
        if (_teams.isNotEmpty) fact(Icons.group_off_outlined, t.teamNoticeDeleteAccount),
        if (_teams.where(_isOnlyOwner).map((team) => team.team.name) case final names when names.isNotEmpty)
          NoticeBox(
            key: const ValueKey('onlyOwner'),
            icon: Icons.warning_amber_rounded,
            color: c.danger,
            text: t.teamNoticeOnlyOwner(joinedNames(names)),
          ),
        const SizedBox(height: 10),
        Divider(color: c.line),
        const SizedBox(height: 18),
        BackupPanel(vault: widget.services.vault, saveOnly: true),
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
