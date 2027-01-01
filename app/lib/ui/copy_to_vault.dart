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
import 'vault_transfer_parts.dart';

List<Vault> vaultsToCopyTo(Vault from) => [
  if (from.takesChanges && from.personal.allVaults.contains(from))
    for (final vault in from.personal.allVaults)
      if (vault != from && vault.takesChanges) vault,
];

bool mayCopyFrom(Vault vault) => vaultsToCopyTo(vault).isNotEmpty;

typedef _Copies = ({Vault target, PlacedCopies placed});

Future<void> copyToVaultWithDialog(BuildContext context, Vault from, List<VaultEntry> entries) async {
  final t = AppLocalizations.of(context);
  final show = undoOf(context);
  final copies = await showDialog<_Copies>(
    context: context,
    builder: (_) => _CopyDialog(from: from, entries: entries),
  );
  if (copies == null) return;
  final (:target, :placed) = copies;
  TakeBack? takeBackOwnDetails;
  final takeBackCopies = await changeForNow(
    target,
    entries: placed.entries,
    togetherWith: placed.ownDetails.isEmpty
        ? null
        : () async => takeBackOwnDetails = await changeForNow(target.personal, entries: placed.ownDetails),
  );
  show(t.copyDone(joinedNames([vaultNameOf(t, target)])), () async {
    await takeBackCopies();
    await takeBackOwnDetails?.call();
  });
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
  late final _nameOf = namesIn(widget.from);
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
                NamedEntries(plan.chosen),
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
                : () => Navigator.pop<_Copies>(context, (target: target, placed: plan.copiesInto(target, _ticked))),
            child: Text(t.copy),
          ),
        ],
      );
    },
  );

  List<Widget> _comingAlong(AppLocalizations t, CopyPlan plan) {
    final entries = plan.comingAlong(_ticked);
    return [
      if (entries.isNotEmpty) ...[FormSectionTitle(t.copyComesAlong), NamedEntries(entries, nameOf: _nameOf)],
    ];
  }

  List<Widget> _secrets(AppLocalizations t, CopyPlan plan) {
    final secrets = plan.secrets;
    if (secrets.isEmpty) return const [];
    return [
      FormSectionTitle(t.copySecrets),
      Text(t.copySecretsHelp, style: TextStyle(color: context.colors.muted, height: 1.45)),
      for (final secret in secrets)
        SecretTile(
          secret: secret,
          entry: plan.entryOf(secret),
          nameOf: _nameOf,
          ticked: _ticked.contains(secret),
          onChanged: (_) => setState(() => _ticked.remove(secret) || _ticked.add(secret)),
        ),
    ];
  }

  List<Widget> _leftOut(AppLocalizations t, CopyPlan plan) => linesUnder(t.copyLeftOut, [
    for (final (:entry, :usedBy) in plan.leftOut) leftOutReason(t, entry, joinedNames(usedBy.map(entryNameOf))),
    if (plan.withoutTheirRoute.isNotEmpty) t.copyLeftOutRoute(joinedNames(plan.withoutTheirRoute.map(entryNameOf))),
  ]);
}
