import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/copy_between_vaults.dart';
import '../vault/folder_place.dart';
import '../vault/host_folders.dart';
import '../vault/models.dart';
import '../vault/move_between_vaults.dart';
import '../vault/vault.dart';
import 'asks_before_closing.dart' show closeRouteOf;
import 'copy_to_vault.dart' show vaultsToCopyTo;
import 'entry_users.dart';
import 'file_texts.dart';
import 'form_section.dart';
import 'vault_screen.dart' show NoticeBox;
import 'vault_switcher.dart';
import 'vault_transfer_parts.dart';

const moveToVaultIcon = Icons.move_up_rounded;

Future<bool> moveHostsToVaultWithDialog(BuildContext context, Vault from, List<HostEntry> hosts) =>
    _moveWithDialog(context, (_) => _MoveDialog(from: from, hosts: hosts));

Future<bool> moveGroupToVaultWithDialog(BuildContext context, Vault from, String group) =>
    _moveWithDialog(context, (_) => _MoveDialog(from: from, group: group));

Future<bool> _moveWithDialog(BuildContext context, WidgetBuilder dialog) async {
  final t = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final movedTo = await showDialog<Vault>(context: context, builder: dialog);
  if (movedTo == null) return false;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(t.moveDone(joinedNames([vaultNameOf(t, movedTo)])))));
  return true;
}

class _MoveDialog extends StatefulWidget {
  const _MoveDialog({required this.from, this.hosts = const [], this.group});

  final Vault from;
  final List<HostEntry> hosts;
  final String? group;

  @override
  State<_MoveDialog> createState() => _MoveDialogState();
}

class _MoveDialogState extends State<_MoveDialog> {
  late Vault? _target = vaultsToCopyTo(widget.from).firstOrNull;
  var _merges = false;
  final _unticked = <EntrySecret>{};
  MovePlan? _moving;
  MoveOutcome? _outcome;
  var _cloudsNotRead = const <CloudLinkEntry>[];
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
    if (_moving != null || _outcome == MoveOutcome.unfinished) return;
    if (mounted && !vaultsToCopyTo(widget.from).contains(_target)) closeRouteOf<Vault>(context);
  }

  MovePlan _planTo(Vault target) => MovePlan.of(
    widget.from,
    target,
    widget.hosts,
    folder: switch (widget.group) {
      null => null,
      final group when _merges && FolderPlace.isTaken(group, target) => FolderPlace.into(group, target),
      final group => FolderPlace.asNew(group, target),
    },
    unticked: {..._unticked},
  );

  Future<void> _move(MovePlan plan) async {
    setState(() {
      _moving = plan;
      _outcome = null;
    });
    final outcome = await plan.carryOut(onNotRead: (links) => _cloudsNotRead = links);
    if (!mounted) return;
    if (outcome == MoveOutcome.moved) return closeRouteOf<Vault>(context, plan.target);
    setState(() {
      _moving = null;
      _outcome = outcome;
    });
    _closeWithoutTarget();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _vaults,
    builder: (context, _) {
      final t = AppLocalizations.of(context);
      final target = _target;
      final plan = _moving ?? (target == null ? null : _planTo(target));
      final isMoving = _moving != null, isOver = _outcome == MoveOutcome.unfinished;
      return PopScope(
        canPop: !isMoving,
        child: AlertDialog(
          title: Text(t.moveToVault),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(top: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_outcome case final outcome? when target != null) _notice(t, outcome, target),
                  if (plan != null && !isOver) ..._about(t, plan),
                ],
              ),
            ),
          ),
          actions: [
            if (isOver)
              FilledButton(
                key: const ValueKey('closeMove'),
                onPressed: () => Navigator.pop(context),
                child: Text(t.close),
              )
            else ...[
              TextButton(onPressed: isMoving ? null : () => Navigator.pop(context), child: Text(t.cancel)),
              FilledButton(
                key: const ValueKey('confirmMove'),
                onPressed: isMoving || plan == null || !plan.isPossible ? null : () => _move(plan),
                child: isMoving
                    ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(t.moveAction),
              ),
            ],
          ],
        ),
      );
    },
  );

  Widget _notice(AppLocalizations t, MoveOutcome outcome, Vault target) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Text(
      switch (outcome) {
        MoveOutcome.changedMeanwhile => t.moveChangedMeanwhile,
        MoveOutcome.unfinished => t.moveUnfinished(
          joinedNames([vaultNameOf(t, widget.from)]),
          joinedNames([vaultNameOf(t, target)]),
        ),
        MoveOutcome.cloudNotRead => t.moveCloudNotRead(joinedNames(_cloudsNotRead.map(entryNameOf))),
        _ => t.moveNotStarted,
      },
      key: ValueKey('moveNotice-${outcome.name}'),
      style: TextStyle(color: context.colors.danger),
    ),
  );

  List<Widget> _about(AppLocalizations t, MovePlan plan) {
    final targets = vaultsToCopyTo(widget.from);
    final block = plan.block;
    return [
      VaultField(
        vault: plan.target,
        except: widget.from,
        onChanged: targets.length == 1 || _moving != null ? null : (vault) => setState(() => _target = vault),
      ),
      if (block != null)
        Text(
          _reasonOf(t, block),
          key: ValueKey('moveBlocked-${block.reason.name}'),
          style: TextStyle(color: context.colors.danger),
        )
      else ...[
        ..._nameTaken(t, plan),
        if (widget.group case final group?) NamedLine(Icons.folder_outlined, joinedNames([leafOf(group)])),
        NamedEntries([
          for (final entry in plan.copies.chosen)
            if (entry is! GroupEntry) entry,
          ...plan.links,
        ], nameOf: _nameOf),
        if (plan.links.isNotEmpty && plan.target is SharedVault)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: NoticeBox(
              key: const ValueKey('cloudSharedKey'),
              icon: Icons.warning_amber_rounded,
              color: context.colors.danger,
              text: t.cloudSharedKey,
            ),
          ),
        if (widget.from is SharedVault)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(t.moveLeavesTeam(joinedNames([vaultNameOf(t, widget.from)]))),
          ),
        ..._staying(t, plan),
        ..._leftOut(t, plan),
        ..._entriesUnder(t.moveComesAlong, plan.unusedAfterwards),
        ..._entriesUnder(t.moveCopiedToo, plan.copiedAndStaying),
        ..._secrets(t, plan),
        ...linesUnder(t.moveLost, [
          for (final secret in plan.lostSecrets)
            if (!plan.copies.secrets.contains(secret))
              secretNameOf(t, secret, _holderOf(secret, plan), nameOf: _nameOf),
          if (plan.hostsLosingOwnSignIn.isNotEmpty)
            t.moveLostOwnSignIn(joinedNames(plan.hostsLosingOwnSignIn.map(entryNameOf))),
        ]),
      ],
    ];
  }

  VaultEntry _holderOf(EntrySecret secret, MovePlan plan) =>
      widget.from.entry<VaultEntry>(secret.entryId) ?? plan.copies.entryOf(secret);

  late final _nameOf = namesIn(widget.from);

  List<Widget> _entriesUnder(String title, List<VaultEntry> entries) => [
    if (entries.isNotEmpty) ...[FormSectionTitle(title), NamedEntries(entries)],
  ];

  List<Widget> _nameTaken(AppLocalizations t, MovePlan plan) {
    final group = widget.group;
    if (group == null || _moving != null || !FolderPlace.isTaken(group, plan.target)) return const [];
    return [
      Text(t.moveNameTaken(leafOf(group))),
      RadioGroup<bool>(
        groupValue: _merges,
        onChanged: (merges) => setState(() => _merges = merges!),
        child: Column(
          children: [
            for (final (merges, label) in [
              (false, t.moveAsNewGroup(FolderPlace.asNew(group, plan.target).to)),
              (true, t.moveMergeGroup),
            ])
              RadioListTile<bool>(
                key: ValueKey(merges ? 'mergeGroup' : 'newGroup'),
                contentPadding: EdgeInsets.zero,
                title: Text(label),
                value: merges,
              ),
          ],
        ),
      ),
      const SizedBox(height: 10),
    ];
  }

  List<Widget> _secrets(AppLocalizations t, MovePlan plan) {
    final secrets = plan.copies.secrets;
    final byGroup = plan.hostsSigningInByFolder;
    final lost = plan.lostSecrets;
    return [
      if (secrets.isNotEmpty) FormSectionTitle(t.copySecrets),
      for (final secret in secrets)
        SecretTile(
          secret: secret,
          entry: _holderOf(secret, plan),
          nameOf: _nameOf,
          ticked: !_unticked.contains(secret),
          onChanged: _moving != null ? null : (_) => setState(() => _unticked.remove(secret) || _unticked.add(secret)),
          warning: switch (plan.namesLeftBehind(secret)) {
            [] => lost.contains(secret) ? t.moveLost : null,
            final names => t.moveSecretAlsoUsedBy(joinedNames(names)),
          },
        ),
      if (byGroup.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            t.moveSignsInByGroup(joinedNames(byGroup.map(entryNameOf))),
            key: const ValueKey('signsInByGroup'),
            style: TextStyle(color: context.colors.danger),
          ),
        ),
    ];
  }

  List<Widget> _leftOut(AppLocalizations t, MovePlan plan) => linesUnder(t.moveLeftOut, [
    for (final (:entry, :usedBy) in plan.copies.leftOut)
      if (joinedNames(usedBy.map(entryNameOf)) case final users)
        entry is CloudLinkEntry
            ? t.moveLeftOutCloud(joinedNames([entryNameOf(entry)]), users)
            : leftOutReason(t, entry, users),
    for (final MapEntry(key: link, value: hosts) in plan.hostsStayingWithoutLink.entries)
      if (hosts.isNotEmpty)
        t.moveCloudLeavesHosts(joinedNames([entryNameOf(link)]), joinedNames(hosts.map(entryNameOf))),
    if (plan.copies.withoutTheirRoute.isNotEmpty)
      t.moveLeftOutRoute(joinedNames(plan.copies.withoutTheirRoute.map(entryNameOf))),
  ]);

  List<Widget> _staying(AppLocalizations t, MovePlan plan) => [
    if (!plan.staying.isEmpty || plan.snippetsLosingHosts.isNotEmpty) FormSectionTitle(t.moveStaying),
    EntryUsersList(key: const ValueKey('stayingUsers'), users: plan.staying),
    if (plan.snippetsLosingHosts.isNotEmpty) NamedEntries(plan.snippetsLosingHosts),
  ];

  String _reasonOf(AppLocalizations t, MoveBlock block) {
    final names = joinedNames(block.entries.map(_nameOf));
    return switch (block.reason) {
      MoveObstacle.newerVersion => t.moveBlockedNewer(names),
      MoveObstacle.differsFromServer => t.moveBlockedUnsettled(names),
    };
  }
}
