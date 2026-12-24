import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/port_forwarding.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'session_bar.dart';
import 'session_tab.dart';

class ConnectionsPage extends StatelessWidget {
  const ConnectionsPage({
    super.key,
    required this.vault,
    required this.tabs,
    required this.forwards,
    required this.onSelect,
    required this.onClose,
    required this.onNew,
    required this.onOpenForwards,
  });

  final Vault vault;
  final List<SessionTab> tabs;
  final ForwardManager forwards;
  final ValueChanged<SessionTab> onSelect;
  final ValueChanged<SessionTab> onClose;
  final VoidCallback onNew;
  final VoidCallback onOpenForwards;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: Listenable.merge([vault, forwards]),
      builder: (context, _) {
        final rules = [
          for (final rule in vault.forwards)
            if (forwards.active(rule.id) != null || forwards.isStarting(rule.id)) rule,
        ];
        if (tabs.isEmpty && rules.isEmpty) return _empty(context);
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
              children: [
                if (tabs.isNotEmpty)
                  _card(c, [
                    for (final (i, tab) in tabs.indexed)
                      SessionRow(
                        key: ValueKey('connection-$i'),
                        tab: tab,
                        onTap: () => onSelect(tab),
                        onClose: () => onClose(tab),
                      ),
                  ]),
                if (rules.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(4, 20, 0, 8),
                    child: Text(
                      t.forwardsTitle,
                      style: text.labelLarge?.copyWith(color: c.muted, fontWeight: FontWeight.w700),
                    ),
                  ),
                  _card(c, [for (final rule in rules) _forward(context, rule)]),
                ],
                const SizedBox(height: 20),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: OutlinedButton.icon(
                    key: const ValueKey('connectionsNew'),
                    icon: const Icon(Icons.add_rounded),
                    label: Text(t.newConnection),
                    onPressed: onNew,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _card(TildeckColors c, List<Widget> rows) => Card.outlined(
    margin: EdgeInsets.zero,
    clipBehavior: Clip.antiAlias,
    child: Column(
      children: [
        for (final (i, row) in rows.indexed) ...[if (i > 0) Divider(height: 1, color: c.line), row],
      ],
    ),
  );

  Widget _forward(BuildContext context, PortForwardEntry rule) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final running = forwards.active(rule.id);
    return ListTile(
      key: ValueKey('connectionForward-${rule.name}'),
      contentPadding: const EdgeInsetsDirectional.only(start: 16, end: 4),
      leading: SizedBox.square(
        dimension: 34,
        child: Icon(Icons.swap_horiz_rounded, color: running == null ? c.muted : c.success),
      ),
      title: Text(
        rule.name,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      subtitle: Text(
        running == null
            ? t.statusConnecting
            : t.forwardListening(
                '${rule.kind == ForwardKind.remote ? t.forwardOnServer : rule.bindHost}:${running.boundPort}',
                running.connections,
              ),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: c.muted, fontSize: 13),
      ),
      trailing: IconButton(
        key: ValueKey('stopForward-${rule.name}'),
        tooltip: t.stopForward,
        icon: const Icon(Icons.stop_circle_outlined, size: 22),
        onPressed: () => forwards.stop(rule.id),
      ),
      onTap: onOpenForwards,
    );
  }

  Widget _empty(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.terminal_rounded, size: 44, color: c.muted.withValues(alpha: 0.6)),
            const SizedBox(height: 16),
            Text(
              t.noConnectionsYet,
              textAlign: TextAlign.center,
              style: TextStyle(color: c.muted, height: 1.5),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              key: const ValueKey('connectionsNew'),
              icon: const Icon(Icons.add_rounded),
              label: Text(t.newConnection),
              onPressed: onNew,
            ),
          ],
        ),
      ),
    );
  }
}
