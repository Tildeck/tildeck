import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../platform/open_link.dart';
import '../updates.dart';
import '../vault/vault.dart';
import 'vault_screen.dart';

class UnreadableVaultPage extends StatefulWidget {
  const UnreadableVaultPage({super.key, required this.vault, this.openLink = openLinkOutside});

  final PersonalVault vault;
  final OpenLink openLink;

  @override
  State<UnreadableVaultPage> createState() => _UnreadableVaultPageState();
}

class _UnreadableVaultPageState extends State<UnreadableVaultPage> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _startOver() => _run(() async {
    final t = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final kept = await widget.vault.setAside();
      messenger.showSnackBar(SnackBar(content: Text(t.vaultSetAside(kept)), duration: const Duration(seconds: 12)));
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text(t.eraseFailed)));
    }
  });

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final problem = widget.vault.problem ?? VaultProblem.damaged;
    final (title, body) = switch (problem) {
      VaultProblem.damaged => (t.vaultDamagedTitle, t.vaultDamagedBody),
      VaultProblem.newerVersion => (t.vaultNewerTitle, t.vaultNewerBody),
      VaultProblem.openElsewhere => (t.vaultOpenElsewhereTitle, t.vaultOpenElsewhereBody),
    };
    return VaultScreen(
      title: title,
      intro: body,
      children: [
        if (problem == VaultProblem.newerVersion) ...[
          FilledButton(
            key: const ValueKey('openReleases'),
            onPressed: () => showLink(context, releasesPage, open: widget.openLink),
            child: Text(t.openReleases),
          ),
          const SizedBox(height: 10),
          OutlinedButton(
            key: const ValueKey('tryAgain'),
            onPressed: _busy ? null : () => _run(widget.vault.load),
            child: Text(t.tryAgain),
          ),
        ] else
          FilledButton(
            key: const ValueKey('tryAgain'),
            onPressed: _busy ? null : () => _run(widget.vault.load),
            child: Text(t.tryAgain),
          ),
        if (problem == VaultProblem.damaged) ...[
          const SizedBox(height: 10),
          OutlinedButton(
            key: const ValueKey('startOver'),
            onPressed: _busy ? null : _startOver,
            child: Text(t.vaultDamagedStartOver),
          ),
        ],
      ],
    );
  }
}
