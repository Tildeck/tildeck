import 'package:flutter/material.dart';

import '../files/files_platform.dart';
import '../l10n/app_localizations.dart';
import '../ssh/terminal_session.dart';
import '../theme.dart';
import '../vault/vault.dart';
import 'file_texts.dart' show startOf;
import 'host_avatar.dart';
import 'session_tab.dart';
import 'vault_switcher.dart';

bool _takes(TerminalTab tab, Shared shared) => shared.files.entries.isEmpty
    ? tab.state == SessionState.connected
    : tab.session.isSsh && tab.session.wasConnected && tab.open;

sealed class ShareTarget {
  const ShareTarget();
}

final class OpenTerminal extends ShareTarget {
  const OpenTerminal(this.tab);

  final TerminalTab tab;
}

final class HostToConnect extends ShareTarget {
  const HostToConnect(this.host);

  final HostPlace host;
}

Future<ShareTarget?> askShareTarget(
  BuildContext context,
  Shared shared, {
  required Iterable<TerminalTab> tabs,
  required Iterable<HostPlace> hosts,
}) async {
  final fitting = [
    for (final tab in tabs)
      if (_takes(tab, shared)) tab,
  ];
  final reached = [
    for (final host in hosts)
      if (host.host.isSsh) host,
  ];
  if (fitting.isEmpty && reached.isEmpty) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(AppLocalizations.of(context).shareNoTerminal), persist: false));
    return null;
  }
  return showModalBottomSheet<ShareTarget>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => _TargetSheet(shared: shared, tabs: fitting, hosts: reached),
  );
}

class _TargetSheet extends StatelessWidget {
  const _TargetSheet({required this.shared, required this.tabs, required this.hosts});

  final Shared shared;
  final List<TerminalTab> tabs;
  final List<HostPlace> hosts;

  Widget _heading(TildeckColors c, String text) => Padding(
    padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 4),
    child: Text(
      text,
      style: TextStyle(color: c.muted, fontSize: 13, fontWeight: FontWeight.w700),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final names = shared.files.entries.map((entry) => entry.name).join(', ');
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.7),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    t.shareWhichTerminal,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    names.isEmpty ? shared.text! : names,
                    key: const ValueKey('sharedWhat'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: c.muted, fontSize: 13),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  if (tabs.isNotEmpty) _heading(c, t.openSessionsTitle),
                  for (final (i, tab) in tabs.indexed)
                    ListTile(
                      key: ValueKey('shareTo-$i'),
                      leading: TabMark(tab: tab, ring: c.surface, size: 34),
                      title: TabTitle(
                        tab: tab,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: Text(tabStatus(t, tab), style: TextStyle(color: c.muted, fontSize: 13)),
                      onTap: () => Navigator.pop(context, OpenTerminal(tab)),
                    ),
                  if (hosts.isNotEmpty) _heading(c, t.shareConnectTo),
                  for (final (:vault, :host) in hosts)
                    ListTile(
                      key: ValueKey('shareToHost-${vault.refTo(host.id)}'),
                      leading: HostAvatar.of(host, size: 34),
                      title: Text(
                        host.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      trailing: VaultBadge.of(vault),
                      subtitle: Text(
                        host.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textDirection: TextDirection.ltr,
                        textAlign: startOf(context),
                        style: TextStyle(color: c.muted, fontSize: 13),
                      ),
                      onTap: () => Navigator.pop(context, HostToConnect(vault.at(host))),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
