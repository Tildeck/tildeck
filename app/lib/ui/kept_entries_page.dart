import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../teams/teams.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import '../vault/when_unlocked.dart';
import 'file_texts.dart';
import 'form_section.dart';
import 'item_card.dart';
import 'page_or_dialog.dart';
import 'team_notice_texts.dart';

typedef _Kept = ({String id, VaultEntry? here, VaultEntry? onServer, String? author, bool newerHere});

Future<void> showKeptEntries(BuildContext context, Teams teams, SharedVault vault) => showPageOrDialog(
  context,
  ({required asDialog}) => _KeptEntriesPage(teams: teams, vault: vault, asDialog: asDialog),
);

({IconData icon, String name, String detail}) _shown(AppLocalizations t, Vault vault, VaultEntry entry) =>
    switch (entry) {
      HostEntry() => (icon: Icons.dns_outlined, name: entry.name, detail: entry.label),
      GroupEntry() => (icon: Icons.folder_outlined, name: entry.name, detail: ''),
      KeyEntry() => (icon: Icons.key_outlined, name: entry.name, detail: entry.fingerprint ?? ''),
      IdentityEntry() => (icon: Icons.badge_outlined, name: entry.name, detail: entry.username),
      SnippetEntry() => (icon: Icons.code_rounded, name: entry.name, detail: entry.command.split('\n').first),
      SnippetFolderEntry() => (icon: Icons.folder_outlined, name: entry.name, detail: ''),
      ProxyEntry() => (icon: Icons.alt_route_rounded, name: entry.name, detail: '${entry.host}:${entry.port}'),
      PortForwardEntry() => (icon: Icons.swap_horiz_rounded, name: entry.name, detail: entry.summary),
      KnownHostEntry() => (
        icon: Icons.verified_user_outlined,
        name: '${entry.address}:${entry.port}',
        detail: entry.fingerprint,
      ),
      CloudLinkEntry() => (
        icon: Icons.cloud_outlined,
        name: entry.provider.title,
        detail: vault.entry<GroupEntry>(entry.groupId)?.name ?? '',
      ),
      CloudRefreshEntry() => (icon: Icons.cloud_sync_outlined, name: t.cloudLastRefresh, detail: ''),
      SharedVaultNameEntry() => (icon: Icons.group_outlined, name: entry.name, detail: ''),
      _ => (icon: Icons.help_outline_rounded, name: t.teamNoticeEntry, detail: ''),
    };

class _KeptEntriesPage extends StatelessWidget {
  const _KeptEntriesPage({required this.teams, required this.vault, required this.asDialog});

  final Teams teams;
  final SharedVault vault;
  final bool asDialog;

  Future<void> _send(BuildContext context, List<_Kept> entries) async {
    final t = AppLocalizations.of(context);
    final older = entries.where((entry) => entry.onServer != null && !entry.newerHere).length;
    if (entries.length > 1 &&
        older > 0 &&
        !await confirmTeamStep(
          context,
          title: t.teamNoticeSendOlderTitle,
          body: t.teamNoticeSendOlderBody(older),
          action: t.teamNoticeSendAll,
        )) {
      return;
    }
    await vault.sendKept([for (final entry in entries) entry.id]);
    if (context.mounted) _closeWhenDone(context);
  }

  Future<void> _drop(BuildContext context, List<_Kept> entries) async {
    final t = AppLocalizations.of(context);
    final sure = await confirmTeamStep(
      context,
      title: t.teamNoticeDropTitle(entries.length),
      body: t.teamNoticeDropBody,
      action: entries.length == 1 ? t.teamNoticeDrop : t.teamNoticeDropAll,
    );
    if (!sure) return;
    await vault.dropKept([for (final entry in entries) entry.id]);
    if (context.mounted) _closeWhenDone(context);
  }

  void _closeWhenDone(BuildContext context) {
    if (vault.isUnlocked && vault.kept.isEmpty) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return Scaffold(
      appBar: pageOrDialogBar(context, sharedVaultText(t, vault), asDialog: asDialog),
      body: ListenableBuilder(
        listenable: vault,
        builder: (context, _) => vault.isUnlocked ? _entries(context, t, vault.kept.toList()) : const SizedBox.shrink(),
      ),
    );
  }

  Widget _entries(BuildContext context, AppLocalizations t, List<_Kept> kept) {
    if (kept.isEmpty) return EmptyPage(text: t.teamNoticeKeptNone);
    final muted = TextStyle(color: context.colors.muted, height: 1.5);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              Text(vault.takesChanges ? t.teamNoticeKeptHelp : t.teamNoticeKeptReader, style: muted),
              const SizedBox(height: 16),
              for (final entry in kept)
                _KeptEntry(
                  vault: vault,
                  entry: entry,
                  author: entry.author == null ? null : personText(t, teams, entry.author!),
                  onDrop: () => _drop(context, [entry]),
                  onSend: vault.takesChanges ? () => _send(context, [entry]) : null,
                ),
            ],
          ),
        ),
        if (kept.length > 1)
          FormFooter(
            children: [
              TextButton(
                key: const ValueKey('dropAllKept'),
                onPressed: () => _drop(context, kept),
                child: Text(t.teamNoticeDropAll),
              ),
              if (vault.takesChanges)
                FilledButton(
                  key: const ValueKey('sendAllKept'),
                  onPressed: () => _send(context, kept),
                  child: Text(t.teamNoticeSendAll),
                ),
            ],
          ),
      ],
    );
  }
}

class _KeptEntry extends StatelessWidget {
  const _KeptEntry({
    required this.vault,
    required this.entry,
    required this.author,
    required this.onDrop,
    required this.onSend,
  });

  final Vault vault;
  final _Kept entry;
  final String? author;
  final VoidCallback onDrop;
  final VoidCallback? onSend;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final here = entry.here == null ? null : _shown(t, vault, entry.here!);
    final onServer = entry.onServer == null ? null : _shown(t, vault, entry.onServer!);
    final title = here ?? onServer;
    final small = TextStyle(color: c.muted, fontSize: context.shape.text(13.5), height: 1.45);
    String text(({IconData icon, String name, String detail}) shown) =>
        [shown.name, shown.detail].where((part) => part.isNotEmpty).map((part) => joinedNames([part])).join(' · ');
    Widget version(String place, String what, {required bool newer, String? by}) => Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(place, style: small.copyWith(fontWeight: FontWeight.w700)),
              if (newer) ...[
                const SizedBox(width: 8),
                Icon(Icons.schedule_rounded, size: 14, color: c.brand),
                const SizedBox(width: 4),
                Text(
                  t.teamNoticeNewer,
                  style: small.copyWith(color: c.brand, fontWeight: FontWeight.w700),
                ),
              ],
            ],
          ),
          Text(what, style: const TextStyle(height: 1.45)),
          if (by != null) Text(t.teamNoticeMadeBy(by), style: small),
        ],
      ),
    );
    final both = here != null && onServer != null;
    return Container(
      key: ValueKey('kept-${entry.id}'),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: c.panel,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.cardLine),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(title?.icon ?? Icons.help_outline_rounded, size: 20, color: c.brand),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title == null ? t.teamNoticeEntry : joinedNames([title.name]),
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
                ),
              ),
            ],
          ),
          version(
            t.teamNoticeHere,
            here == null ? t.teamNoticeDeletedHere : text(here),
            newer: both && entry.newerHere,
            by: author,
          ),
          version(
            t.teamNoticeOnServer,
            onServer == null ? t.teamNoticeNotThere : text(onServer),
            newer: both && !entry.newerHere,
          ),
          if (both && here == onServer)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(t.teamNoticeOtherDetails, style: small),
            ),
          const SizedBox(height: 12),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton(key: ValueKey('dropKept-${entry.id}'), onPressed: onDrop, child: Text(t.teamNoticeDrop)),
              if (onSend != null)
                FilledButton(key: ValueKey('sendKept-${entry.id}'), onPressed: onSend, child: Text(t.teamNoticeSend)),
            ],
          ),
        ],
      ),
    );
  }
}
