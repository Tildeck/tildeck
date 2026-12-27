import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/copy_between_vaults.dart';
import '../vault/models.dart';
import '../vault/take_back.dart';
import '../vault/vault.dart';
import 'asks_before_closing.dart' show closeRouteOf;
import 'file_texts.dart';
import 'form_section.dart';
import 'undo.dart';
import 'vault_switcher.dart';

List<Vault> vaultsToCopyTo(Vault from) => [
  if (from.takesChanges)
    for (final vault in from.personal.allVaults)
      if (vault != from && vault.takesChanges) vault,
];

bool mayCopyFrom(Vault vault) => vaultsToCopyTo(vault).isNotEmpty;

typedef _Copies = ({Vault target, List<VaultEntry> entries});

Future<void> copyToVaultWithDialog(BuildContext context, Vault from, List<VaultEntry> entries) async {
  final t = AppLocalizations.of(context);
  final show = undoOf(context);
  final copies = await showDialog<_Copies>(
    context: context,
    builder: (_) => _CopyDialog(from: from, entries: entries),
  );
  if (copies == null) return;
  final takeBack = await changeForNow(copies.target, entries: copies.entries);
  show(t.copyDone(joinedNames([vaultNameOf(t, copies.target)])), takeBack);
}

class _CopyDialog extends StatefulWidget {
  const _CopyDialog({required this.from, required this.entries});

  final Vault from;
  final List<VaultEntry> entries;

  @override
  State<_CopyDialog> createState() => _CopyDialogState();
}

class _CopyDialogState extends State<_CopyDialog> {
  late Vault? _target = vaultsToCopyTo(widget.from).firstOrNull;
  final _ticked = <EntrySecret>{};
  late final _vaults = Listenable.merge([widget.from, widget.from.personal]);

  @override
  void initState() {
    super.initState();
    _vaults.addListener(_closeWithoutTarget);
  }

  @override
  void dispose() {
    _vaults.removeListener(_closeWithoutTarget);
    super.dispose();
  }

  void _closeWithoutTarget() {
    if (mounted && !vaultsToCopyTo(widget.from).contains(_target)) closeRouteOf<void>(context);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _vaults,
    builder: (context, _) {
      final t = AppLocalizations.of(context);
      final targets = vaultsToCopyTo(widget.from);
      final target = _target;
      final plan = CopyPlan.of(widget.from, widget.entries);
      return AlertDialog(
        title: Text(t.copyToVault),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(top: 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (target != null)
                  VaultField(
                    vault: target,
                    except: widget.from,
                    onChanged: targets.length == 1 ? null : (vault) => setState(() => _target = vault),
                  ),
                ..._named(t, plan.chosen),
                ..._comingAlong(t, plan),
                ..._secrets(t, plan),
                ..._leftOut(t, plan),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
          FilledButton(
            key: const ValueKey('confirmCopy'),
            onPressed: target == null || !plan.copiesSomething(_ticked)
                ? null
                : () => Navigator.pop<_Copies>(context, (target: target, entries: plan.copiesFor(target, _ticked))),
            child: Text(t.copy),
          ),
        ],
      );
    },
  );

  List<Widget> _comingAlong(AppLocalizations t, CopyPlan plan) {
    final entries = plan.comingAlong(_ticked);
    return [
      if (entries.isNotEmpty) ...[FormSectionTitle(t.copyComesAlong), ..._named(t, entries)],
    ];
  }

  List<Widget> _named(AppLocalizations t, List<VaultEntry> entries) {
    final names = <IconData, List<String>>{};
    for (final entry in entries) {
      (names[_iconOf(entry)] ??= []).add(_nameOf(entry));
    }
    return [
      for (final MapEntry(key: icon, value: names) in names.entries)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 20, color: context.colors.brand),
              const SizedBox(width: 12),
              Expanded(child: Text(joinedNames(names))),
            ],
          ),
        ),
    ];
  }

  List<Widget> _secrets(AppLocalizations t, CopyPlan plan) {
    final secrets = plan.secrets;
    if (secrets.isEmpty) return const [];
    return [
      FormSectionTitle(t.copySecrets),
      Text(t.copySecretsHelp, style: TextStyle(color: context.colors.muted, height: 1.45)),
      for (final secret in secrets) _secretTile(t, secret, plan.entryOf(secret)),
    ];
  }

  Widget _secretTile(AppLocalizations t, EntrySecret secret, VaultEntry entry) {
    final name = joinedNames([_nameOf(entry)]);
    final help = switch (entry) {
      KeyEntry() => t.copyPrivateKeyHelp,
      ProxyEntry() => t.copyProxyPasswordHelp,
      _ => null,
    };
    return CheckboxListTile(
      key: ValueKey('copySecret-${secret.kind.name}-${secret.entryId}'),
      contentPadding: EdgeInsets.zero,
      controlAffinity: ListTileControlAffinity.leading,
      secondary: Icon(_iconOf(entry), size: 20, color: context.colors.muted),
      title: Text(switch (secret.kind) {
        SecretKind.password => t.copyPasswordOf(name),
        SecretKind.telnetPassword => t.copyTelnetPasswordOf(name),
        SecretKind.privateKey when (entry as KeyEntry).passphrase != null => t.copyPrivateKeyWithPassphraseOf(name),
        SecretKind.privateKey => t.copyPrivateKeyOf(name),
      }),
      subtitle: help == null ? null : Text(help),
      value: _ticked.contains(secret),
      onChanged: (_) => setState(() => _ticked.remove(secret) || _ticked.add(secret)),
    );
  }

  List<Widget> _leftOut(AppLocalizations t, CopyPlan plan) {
    final lines = [
      for (final (:entry, :usedBy) in plan.leftOut) _reasonOf(t, entry, joinedNames(usedBy.map(_nameOf))),
      if (plan.withoutTheirRoute.isNotEmpty) t.copyLeftOutRoute(joinedNames(plan.withoutTheirRoute.map(_nameOf))),
    ];
    return [
      if (lines.isNotEmpty) FormSectionTitle(t.copyLeftOut),
      for (final line in lines) Padding(padding: const EdgeInsets.only(bottom: 6), child: Text(line)),
    ];
  }
}

String _reasonOf(AppLocalizations t, VaultEntry entry, String hosts) {
  final name = joinedNames([_nameOf(entry)]);
  return switch (entry) {
    KeyEntry(deviceKey: _?) => t.copyLeftOutDeviceKey(name),
    RelayEntry() => t.copyLeftOutRelay(name, hosts),
    CloudLinkEntry() => t.copyLeftOutCloud(name, hosts),
    _ => t.copyLeftOutSecurityKey(name),
  };
}

String _nameOf(VaultEntry entry) => switch (entry) {
  HostEntry(:final name) ||
  KeyEntry(:final name) ||
  IdentityEntry(:final name) ||
  ProxyEntry(:final name) ||
  RelayEntry(:final name) ||
  SnippetEntry(:final name) ||
  PortForwardEntry(:final name) => name,
  CloudLinkEntry(:final provider) => provider.title,
  _ => '',
};

IconData _iconOf(VaultEntry entry) => switch (entry) {
  HostEntry() => Icons.dns_outlined,
  KeyEntry() => Icons.key_outlined,
  IdentityEntry() => Icons.badge_outlined,
  SnippetEntry() => Icons.code_rounded,
  PortForwardEntry() => Icons.swap_horiz_rounded,
  _ => Icons.alt_route_rounded,
};
