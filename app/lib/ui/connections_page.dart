import 'package:flutter/material.dart';

import '../files/transfers.dart';
import '../l10n/app_localizations.dart';
import '../ssh/port_forwarding.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'port_forwards_page.dart' show ConnectRule, forwardStatusText;
import 'file_texts.dart' show startOf;
import 'session_bar.dart';
import 'session_tab.dart';
import 'transfers_view.dart';

typedef TransferConnection = ({String label, int transfers});

class ConnectionsPage extends StatelessWidget {
  const ConnectionsPage({
    super.key,
    required this.vault,
    required this.tabs,
    required this.forwards,
    required this.connectRule,
    required this.transferring,
    required this.onSelect,
    required this.onClose,
    required this.onMenu,
    required this.onNew,
    required this.onOpenForwards,
  });

  final PersonalVault vault;
  final List<SessionTab> tabs;
  final ForwardManager forwards;
  final ConnectRule connectRule;
  final List<TransferConnection> Function() transferring;
  final ValueChanged<SessionTab> onSelect;
  final ValueChanged<SessionTab> onClose;
  final void Function(SessionTab tab, Offset at) onMenu;
  final VoidCallback onNew;
  final VoidCallback onOpenForwards;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    Widget heading(String title) => Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(4, 20, 0, 8),
      child: Text(
        title,
        style: text.labelLarge?.copyWith(color: c.muted, fontWeight: FontWeight.w700),
      ),
    );
    return ListenableBuilder(
      listenable: Listenable.merge([vault, forwards, TransferCenter.instance]),
      builder: (context, _) {
        final rules = [
          for (final place in vault.allVaults)
            for (final rule in place.forwards)
              if (place.refTo(rule.id) case final id when forwards.isOn(id) || forwards.problemOf(id) != null)
                (vault: place, rule: rule),
        ];
        final transferring = this.transferring();
        if (tabs.isEmpty && rules.isEmpty && transferring.isEmpty) return _empty(context);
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
                        onMenu: (at) => onMenu(tab, at),
                      ),
                  ]),
                if (transferring.isNotEmpty) ...[
                  heading(t.transfersTitle),
                  _card(c, [for (final connection in transferring) _transfers(context, connection)]),
                ],
                if (rules.isNotEmpty) ...[
                  heading(t.forwardsTitle),
                  _card(c, [for (final (:vault, :rule) in rules) _forward(context, vault, rule)]),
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

  Widget _transfers(BuildContext context, TransferConnection connection) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return ListTile(
      key: ValueKey('connectionTransfers-${connection.label}'),
      contentPadding: const EdgeInsetsDirectional.only(start: 16, end: 16),
      leading: SizedBox.square(dimension: 34, child: Icon(Icons.swap_vert_rounded, color: c.success)),
      title: Text(
        connection.label,
        textDirection: TextDirection.ltr,
        textAlign: startOf(context),
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      subtitle: Text(t.transfersRunning(connection.transfers), style: TextStyle(color: c.muted, fontSize: 13)),
      onTap: () => TransferStrip.open(context, TransferCenter.instance),
    );
  }

  Widget _forward(BuildContext context, Vault vault, PortForwardEntry rule) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final id = vault.refTo(rule.id);
    final running = forwards.active(id);
    final failed = !forwards.isOn(id);
    final host = vault.entry<HostEntry>(rule.hostId);
    return ListTile(
      key: ValueKey('connectionForward-${rule.name}'),
      contentPadding: const EdgeInsetsDirectional.only(start: 16, end: 4),
      leading: SizedBox.square(
        dimension: 34,
        child: Icon(
          Icons.swap_horiz_rounded,
          color: failed
              ? c.danger
              : running == null
              ? c.muted
              : c.success,
        ),
      ),
      title: Text(
        rule.name,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      subtitle: Text(
        forwardStatusText(t, id, rule, forwards),
        style: TextStyle(color: failed ? c.danger : c.muted, fontSize: 13),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (failed && host != null)
            IconButton(
              key: ValueKey('retryForward-${rule.name}'),
              tooltip: t.tryAgain,
              icon: const Icon(Icons.refresh_rounded, size: 22),
              onPressed: () => forwards.start((id: id, rule: rule, connect: connectRule(context, vault.at(host)))),
            ),
          IconButton(
            key: ValueKey('stopForward-${rule.name}'),
            tooltip: failed ? t.removeFromList : t.stopForward,
            icon: Icon(failed ? Icons.close_rounded : Icons.stop_circle_outlined, size: failed ? 20 : 22),
            onPressed: () => forwards.stop(id),
          ),
        ],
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
