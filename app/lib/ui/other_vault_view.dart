import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../sync/account_service.dart';
import '../sync/sync_server.dart';
import '../theme.dart';
import '../vault/vault.dart' show UnreadableEntries;
import 'account_page.dart';
import 'choice_card.dart';
import 'two_factor.dart';
import 'vault_screen.dart';

class OtherVaultView extends StatefulWidget {
  const OtherVaultView({super.key, required this.other, required this.hosts, required this.onDone, this.onCancel});

  final OtherVault other;

  final int hosts;

  final ValueChanged<String> onDone;
  final VoidCallback? onCancel;

  @override
  State<OtherVaultView> createState() => _OtherVaultViewState();
}

class _OtherVaultViewState extends State<OtherVaultView> {
  bool _busy = false;
  String? _error;

  Future<void> _run(Future<String> Function(AppLocalizations t) action) async {
    if (_busy) return;
    final t = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      widget.onDone(await _withRequiredTwoFactor(() => action(t)));
    } on SyncFailure catch (e) {
      final text = e.code == 'email_not_verified'
          ? t.problemEmailNotConfirmed(widget.other.account.email)
          : accountErrorText(t, e);
      if (mounted) setState(() => _error = text);
    } on UnreadableEntries catch (e) {
      if (mounted) setState(() => _error = t.otherVaultUnreadable(e.count));
    } catch (_) {
      if (mounted) setState(() => _error = t.problemNotSaved);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<T> _withRequiredTwoFactor<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on SyncFailure catch (e) {
      if (e.code != 'totp_setup_required' || !mounted) rethrow;
      final other = widget.other;
      if (!await setUpTwoFactor(context, other.service, account: other.account, required: true)) rethrow;
      return action();
    }
  }

  Future<void> _bring() => _run((t) async {
    final result = await widget.other.bringEntries();
    return t.otherVaultBrought(result.added, result.already);
  });

  Future<void> _replace() async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) {
        final t = AppLocalizations.of(context);
        final c = context.colors;
        return AlertDialog(
          title: Text(t.otherVaultReplaceTitle),
          content: SizedBox(width: 420, child: Text(t.otherVaultReplaceBody(widget.hosts))),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t.cancel)),
            FilledButton(
              key: const ValueKey('otherVaultReplaceConfirm'),
              style: FilledButton.styleFrom(backgroundColor: c.danger, foregroundColor: c.page),
              onPressed: () => Navigator.pop(context, true),
              child: Text(t.otherVaultReplaceConfirm),
            ),
          ],
        );
      },
    );
    if (sure != true) return;
    await _run((t) async {
      await widget.other.replaceVault();
      return t.otherVaultReplaced;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(t.otherVaultTitle, style: text.headlineMedium?.copyWith(fontWeight: FontWeight.w800, height: 1.15)),
        const SizedBox(height: 10),
        Text(t.otherVaultIntro, style: text.bodyLarge?.copyWith(color: c.muted, height: 1.5)),
        if (widget.other.service.vault.sharedVaults.isNotEmpty) ...[
          const SizedBox(height: 16),
          NoticeBox(
            key: const ValueKey('sharedVaultsLeave'),
            icon: Icons.warning_amber_rounded,
            color: c.danger,
            text: t.teamNoticeOtherVault,
          ),
        ],
        const SizedBox(height: 22),
        ChoiceCard(
          key: const ValueKey('otherVaultBring'),
          icon: Icons.playlist_add_rounded,
          title: t.otherVaultBring,
          help: t.otherVaultBringHelp,
          onTap: _busy ? null : _bring,
        ),
        ChoiceCard(
          key: const ValueKey('otherVaultReplace'),
          icon: Icons.swap_horiz_rounded,
          color: c.danger,
          title: t.otherVaultReplace,
          help: t.otherVaultReplaceHelp,
          onTap: _busy ? null : _replace,
        ),
        const SizedBox(height: 4),
        Text(t.otherVaultPassword, style: text.bodyMedium?.copyWith(color: c.muted, height: 1.5)),
        ErrorLine(_error, key: const ValueKey('otherVaultError')),
        const SizedBox(height: 20),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton(
            key: const ValueKey('otherVaultCancel'),
            onPressed: _busy ? null : widget.onCancel,
            child: Text(_busy ? t.working : t.cancel),
          ),
        ),
      ],
    );
  }
}
