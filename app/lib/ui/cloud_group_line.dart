import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../cloud/cloud_merge.dart';
import '../cloud/cloud_refresher.dart';
import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/host_folders.dart';
import '../vault/models.dart';
import '../vault/take_back.dart';
import '../vault/vault.dart';
import 'cloud_link_page.dart';
import 'cloud_problems.dart';
import 'host_actions.dart';
import 'undo.dart';

List<CloudLinkEntry> cloudLinksOfGroup(Vault vault, String path) {
  final ids = {
    for (final group in vault.groups)
      if (canonicalGroup(group.name) == path) group.id,
  };
  return [...vault.cloudLinks.where((link) => ids.contains(link.groupId))];
}

class CloudGroupLine extends StatelessWidget {
  const CloudGroupLine({super.key, required this.vault, required this.link});

  final Vault vault;
  final CloudLinkEntry link;

  @override
  Widget build(BuildContext context) {
    final refresher = CloudRefresher.of(vault);
    return ListenableBuilder(listenable: refresher, builder: (context, _) => _line(context, refresher));
  }

  Widget _line(BuildContext context, CloudRefresher refresher) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final mayChange = vault.takesChanges;
    final running = refresher.isRunning(link.id);
    final result = vault.lastCloudRefresh(link.id)?.result;
    final absent = absentHosts(vault, link);
    final muted = TextStyle(color: c.muted, fontSize: 12.5, height: 1.4);
    return Container(
      key: ValueKey('cloudLine-${link.id}'),
      margin: const EdgeInsets.only(bottom: 10),
      padding: mayChange
          ? const EdgeInsetsDirectional.fromSTEB(12, 4, 4, 4)
          : const EdgeInsetsDirectional.fromSTEB(12, 10, 4, 10),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.cloud_outlined, size: 18, color: c.brand),
              const SizedBox(width: 10),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: link.provider.title,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      TextSpan(text: '   ${running ? t.cloudReading : _summary(context, t)}', style: muted),
                    ],
                  ),
                ),
              ),
              if (running)
                IconButton(
                  key: ValueKey('cloudStop-${link.id}'),
                  tooltip: t.cancel,
                  icon: const Stack(
                    alignment: Alignment.center,
                    children: [
                      SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                      Icon(Icons.close_rounded, size: 12),
                    ],
                  ),
                  onPressed: () => refresher.cancel(link.id),
                )
              else if (mayChange)
                IconButton(
                  key: ValueKey('cloudRefresh-${link.id}'),
                  tooltip: t.refresh,
                  icon: const Icon(Icons.refresh_rounded, size: 19),
                  onPressed: () => refresher.refresh(link),
                ),
              if (mayChange)
                IconButton(
                  key: ValueKey('cloudSettings-${link.id}'),
                  tooltip: t.cloudLinkSettings,
                  icon: const Icon(Icons.settings_outlined, size: 18),
                  onPressed: running ? null : () => showCloudLink(context, vault, provider: link.provider, link: link),
                ),
            ],
          ),
          if (!running) ..._problems(t, c, result?.problems ?? const []),
          if (!running && absent.isNotEmpty)
            _notice(
              c,
              Icons.cloud_off_outlined,
              t.cloudAbsentHosts(absent.length),
              action: !mayChange
                  ? null
                  : TextButton(
                      key: ValueKey('cloudReview-${link.id}'),
                      onPressed: () => _review(context, absent),
                      child: Text(t.cloudReview),
                    ),
            ),
          if (!running && result != null && result.deletedByUser > 0)
            _notice(
              c,
              Icons.delete_outline_rounded,
              t.cloudDeletedHere(result.deletedByUser),
              action: !mayChange
                  ? null
                  : TextButton(
                      key: ValueKey('cloudBringBack-${link.id}'),
                      onPressed: () => refresher.refresh(link, bringBackDeleted: true),
                      child: Text(t.cloudBringBack),
                    ),
            ),
          if (!running && result != null && result.withoutAddress > 0)
            _notice(c, Icons.info_outline_rounded, t.cloudWithoutAddress(result.withoutAddress)),
        ],
      ),
    );
  }

  String _summary(BuildContext context, AppLocalizations t) {
    final last = vault.lastCloudRefresh(link.id);
    if (last == null) return t.cloudNeverRefreshed;
    final result = last.result;
    final locale = Localizations.localeOf(context).toString();
    return [
      t.cloudRefreshedAt(DateFormat.yMMMd(locale).add_Hm().format(last.at.toLocal())),
      if (result.added > 0) t.cloudAdded(result.added),
      if (result.updated > 0) t.cloudUpdated(result.updated),
      if (result.added == 0 && result.updated == 0 && result.problems.isEmpty) t.cloudNothingNew,
    ].join(' · ');
  }

  static const _shownProblems = 2;

  List<Widget> _problems(AppLocalizations t, TildeckColors c, List<CloudProblem> problems) => [
    for (final problem in problems.take(_shownProblems))
      _notice(c, Icons.error_outline_rounded, cloudProblemText(t, problem), color: c.danger),
    if (problems.length > _shownProblems)
      Tooltip(
        message: problems.skip(_shownProblems).map((p) => cloudProblemText(t, p)).join('\n'),
        child: _notice(c, Icons.more_horiz_rounded, t.cloudProblemsMore(problems.length - _shownProblems)),
      ),
  ];

  Widget _notice(TildeckColors c, IconData icon, String text, {Color? color, Widget? action}) => Padding(
    padding: const EdgeInsetsDirectional.only(end: 8, bottom: 4),
    child: Row(
      children: [
        Icon(icon, size: 18, color: color ?? c.muted),
        const SizedBox(width: 10),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(text, style: TextStyle(fontSize: 12.5, height: 1.4, color: color == null ? c.muted : c.ink)),
          ),
        ),
        ?action,
      ],
    ),
  );

  Future<void> _review(BuildContext context, List<HostEntry> absent) async {
    final decision = await showDialog<({bool remove, List<HostEntry> hosts})>(
      context: context,
      builder: (_) => _ReviewDialog(provider: link.provider, absent: absent),
    );
    if (decision == null || !context.mounted || !vault.takesChanges) return;
    final shownAs = {for (final host in decision.hosts) host.id: host.cloud!.absence};
    final hosts = [
      for (final host in absentHosts(vault, link))
        if (shownAs[host.id] == host.cloud!.absence) host,
    ];
    if (hosts.isEmpty) return;
    if (decision.remove) {
      await deleteHosts(context, vault, hosts);
      return;
    }
    final show = undoOf(context);
    final message = AppLocalizations.of(context).cloudHostsKept(hosts.length);
    show(message, await changeForNow(vault, entries: [for (final host in hosts) host.copyWith(cloud: () => null)]));
  }
}

class _ReviewDialog extends StatefulWidget {
  const _ReviewDialog({required this.provider, required this.absent});

  final CloudProvider provider;
  final List<HostEntry> absent;

  @override
  State<_ReviewDialog> createState() => _ReviewDialogState();
}

class _ReviewDialogState extends State<_ReviewDialog> {
  late final _chosen = {
    for (final host in widget.absent)
      if (host.cloud!.absence == CloudAbsence.gone) host.id,
  };

  void _decide({required bool remove}) =>
      Navigator.pop(context, (remove: remove, hosts: [...widget.absent.where((host) => _chosen.contains(host.id))]));

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return AlertDialog(
      title: Text(t.cloudReviewTitle),
      content: SizedBox(
        width: 420,
        child: ListView(
          shrinkWrap: true,
          children: [
            Text(t.cloudReviewBody, style: TextStyle(color: c.muted, height: 1.5)),
            const SizedBox(height: 8),
            for (final host in widget.absent)
              CheckboxListTile(
                key: ValueKey('cloudAbsent-${host.id}'),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(host.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text(
                  host.cloud!.absence == CloudAbsence.gone ? t.cloudGone(widget.provider.title) : t.cloudLeftOut,
                  style: TextStyle(color: c.muted, fontSize: 12.5),
                ),
                value: _chosen.contains(host.id),
                onChanged: (on) => setState(() => on == true ? _chosen.add(host.id) : _chosen.remove(host.id)),
              ),
          ],
        ),
      ),
      actionsOverflowButtonSpacing: 4,
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        TextButton(
          key: const ValueKey('cloudKeep'),
          onPressed: _chosen.isEmpty ? null : () => _decide(remove: false),
          child: Text(t.cloudKeepHosts),
        ),
        FilledButton(
          key: const ValueKey('cloudRemove'),
          style: FilledButton.styleFrom(backgroundColor: c.danger),
          onPressed: _chosen.isEmpty ? null : () => _decide(remove: true),
          child: Text(t.deleteAction),
        ),
      ],
    );
  }
}
