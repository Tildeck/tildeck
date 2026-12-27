import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/shown_vaults.dart';
import '../vault/vault.dart';
import 'desktop_sidebar.dart' show isDesktopLayout;

String vaultNameOf(AppLocalizations t, Vault vault) => switch (vault) {
  SharedVault(:final name) => name.isEmpty ? t.unnamedVault : name,
  _ => t.personalVault,
};

class VaultSwitcher extends StatelessWidget {
  const VaultSwitcher({super.key, required this.vault, this.padding = EdgeInsets.zero});

  final PersonalVault vault;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([vault, ShownVaults.of(vault)]),
    builder: (context, _) {
      if (vault.sharedVaults.isEmpty) return const SizedBox.shrink();
      final t = AppLocalizations.of(context);
      final shown = ShownVaults.of(vault);
      Widget choice(String id, String label, IconData icon, Vault? only) => Padding(
        padding: const EdgeInsetsDirectional.only(end: 8),
        child: ChoiceChip(
          key: ValueKey('showVault-$id'),
          avatar: Icon(icon, size: 16, color: context.colors.brand),
          showCheckmark: false,
          label: Text(label),
          selected: shown.only == only,
          onSelected: (_) => shown.show(only),
        ),
      );
      return SingleChildScrollView(
        key: const ValueKey('vaultSwitcher'),
        scrollDirection: Axis.horizontal,
        padding: padding,
        child: Row(
          children: [
            choice('all', t.allVaults, Icons.layers_outlined, null),
            choice('personal', t.personalVault, Icons.person_outline_rounded, vault),
            for (final shared in vault.sharedVaults)
              choice(shared.vaultId, vaultNameOf(t, shared), Icons.group_outlined, shared),
          ],
        ),
      );
    },
  );
}

Widget withVaultSwitcher(PersonalVault vault, Widget page) => Column(
  crossAxisAlignment: CrossAxisAlignment.stretch,
  children: [
    Builder(
      builder: (context) => VaultSwitcher(
        vault: vault,
        padding: EdgeInsets.symmetric(horizontal: isDesktopLayout(context) ? 28 : 12, vertical: 4),
      ),
    ),
    Expanded(child: page),
  ],
);

class VaultBadge extends StatelessWidget {
  const VaultBadge._(this.vault);

  static Widget? of(Vault vault) => vault is SharedVault ? VaultBadge._(vault) : null;

  final SharedVault vault;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final name = vaultNameOf(AppLocalizations.of(context), vault);
    return Container(
      key: ValueKey('vaultBadge-${vault.vaultId}'),
      constraints: const BoxConstraints(maxWidth: 150),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(color: c.brand.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(20)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.group_outlined, size: 13, color: c.brand),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, color: c.brand),
            ),
          ),
        ],
      ),
    );
  }
}

Widget withVaultBadge(Vault vault, Widget details) => switch (VaultBadge.of(vault)) {
  null => details,
  final badge => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      details,
      const SizedBox(height: 6),
      Align(alignment: AlignmentDirectional.centerStart, child: badge),
    ],
  ),
};

class VaultHeading extends StatelessWidget {
  const VaultHeading(this.vault, {super.key});

  final Vault vault;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final shared = vault is SharedVault;
    return Padding(
      key: ValueKey('vaultHeading-${vault.sharedId ?? 'personal'}'),
      padding: const EdgeInsets.only(top: 18, bottom: 2),
      child: Row(
        children: [
          Icon(shared ? Icons.group_outlined : Icons.person_outline_rounded, size: 18, color: c.brand),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              vaultNameOf(AppLocalizations.of(context), vault),
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
    );
  }
}

class VaultField extends StatelessWidget {
  const VaultField({super.key, required this.vault, required this.onChanged, this.except});

  final Vault vault;
  final Vault? except;
  final ValueChanged<Vault>? onChanged;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final choices = [
      for (final choice in vault.personal.allVaults)
        if ((choice.takesChanges || choice == vault) && choice != except) choice,
    ];
    if (vault.personal.sharedVaults.isEmpty) return const SizedBox.shrink();
    final decoration = InputDecoration(labelText: t.vaultLabel, prefixIcon: const Icon(Icons.layers_outlined));
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: switch (onChanged) {
        null => InputDecorator(
          key: const ValueKey('vaultOfEntry'),
          decoration: decoration,
          child: Text(vaultNameOf(t, vault), overflow: TextOverflow.ellipsis),
        ),
        final onChanged => DropdownButtonFormField<Vault>(
          key: const ValueKey('chooseVault'),
          initialValue: vault,
          isExpanded: true,
          decoration: decoration,
          items: [
            for (final choice in choices)
              DropdownMenuItem(
                key: ValueKey('inVault-${choice.sharedId ?? 'personal'}'),
                value: choice,
                child: Text(vaultNameOf(t, choice), overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: (chosen) {
            if (chosen != null && chosen != vault) onChanged(chosen);
          },
        ),
      },
    );
  }
}
