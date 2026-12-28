import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/quick_target.dart';
import '../ssh/ssh_connector.dart';
import '../vault/host_settings.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'command_palette.dart';
import 'connect_form.dart';

HostEntry quickHost(Vault vault, QuickTarget target, {bool directOnly = false}) =>
    savedHostAt(vault, target, directOnly: directOnly) ??
    HostEntry(
      id: vault.newId(),
      name: target.host,
      host: target.host,
      port: target.portOrUsual,
      ownPort: target.port != null,
      username: target.username,
      protocol: target.telnet ? ConnectionProtocol.telnet : ConnectionProtocol.ssh,
    );

HostPlace? placeOfConnection(PersonalVault vault, ConnectionLogEntry connection) {
  final saved = vault.placeOf(connection.hostId);
  if (saved != null) return saved;
  if (connection.agentId != null || (connection.hostId?.contains('/') ?? false)) return null;
  final address = switch (connection.protocol) {
    ConnectionProtocol.serial || ConnectionProtocol.local => null,
    ConnectionProtocol.telnet => QuickTarget.parse('telnet://${connection.label}'),
    ConnectionProtocol.ssh => QuickTarget.parse('ssh://${connection.label}') ?? QuickTarget.parse(connection.label),
    null => QuickTarget.parse(connection.label),
  };
  return address == null ? null : vault.at(quickHost(vault, address));
}

const _recentShown = 10;

typedef RecentPlace = ({String id, HostPlace place, bool saved});

List<RecentPlace> recentPlaces(PersonalVault vault) {
  final recent = <String, RecentPlace>{};
  final addresses = <String>{};
  for (final entry in vault.history) {
    if (recent.length == _recentShown) break;
    if (vault.placeOf(entry.hostId) == null &&
        !addresses.add('${entry.protocol?.name} ${entry.agentId} ${entry.label}')) {
      continue;
    }
    final place = placeOfConnection(vault, entry);
    if (place == null) continue;
    final host = place.host, saved = place.vault.entry<HostEntry>(host.id) != null;
    final id = saved ? place.vault.refTo(host.id) : 'unsaved:${host.protocol.name}:${host.label}';
    recent.putIfAbsent(id, () => (id: id, place: place, saved: saved));
  }
  return recent.values.toList();
}

HostEntry? savedHostAt(Vault vault, QuickTarget target, {bool directOnly = false}) {
  final matches = [
    for (final host in vault.hosts)
      if ((target.telnet ? host.isTelnet : host.isSsh) && host.host.toLowerCase() == target.host.toLowerCase())
        if (withInheritedAddress(vault, host) case final address
            when address.port == target.portOrUsual && (target.username.isEmpty || address.username == target.username))
          if (!directOnly || isReachedDirectly(vault, host)) host,
  ];
  return target.username.isEmpty && matches.length > 1 ? null : matches.firstOrNull;
}

List<HostEntry> savedHostsLike(Vault vault, String typed) {
  final text = (QuickTarget.parse(typed)?.host ?? typed.trim()).toLowerCase();
  if (text.length < 2) return const [];
  return [
    for (final host in vault.hosts)
      if (host.name.toLowerCase().contains(text) || host.host.toLowerCase().contains(text)) host,
  ];
}

PaletteItem? quickConnectItem(AppLocalizations t, Vault vault, String query, ValueChanged<QuickTarget> connect) {
  final target = QuickTarget.parse(query);
  if (target == null) return null;
  return PaletteItem(
    icon: Icons.bolt_rounded,
    title: t.connectTo(target.label),
    kind: target.telnet ? 'Telnet' : 'SSH',
    target: savedHostAt(vault, target) == null ? PaletteTarget.command : PaletteTarget.server,
    run: () => connect(target),
  );
}

Future<void> showQuickConnect(
  BuildContext context,
  Vault vault, {
  required bool asDialog,
  PersonalVault? recentOf,
  QuickTarget? address,
  ConnectionProtocol protocol = ConnectionProtocol.ssh,
  required ValueChanged<ConnectionTarget> onConnect,
  ValueChanged<ConnectionTarget>? onFiles,
}) {
  Widget page(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        recentOf == null ? AppLocalizations.of(context).quickConnect : AppLocalizations.of(context).newConnection,
      ),
      automaticallyImplyLeading: !asDialog,
      actions: [
        if (asDialog)
          IconButton(
            tooltip: AppLocalizations.of(context).close,
            icon: const Icon(Icons.close_rounded),
            onPressed: () => Navigator.pop(context),
          ),
      ],
    ),
    body: ConnectForm(
      vault: vault,
      recentOf: recentOf,
      address: address,
      protocol: protocol,
      onConnect: (target) {
        Navigator.pop(context);
        onConnect(target);
      },
      onFiles: onFiles == null
          ? null
          : (target) {
              Navigator.pop(context);
              onFiles(target);
            },
    ),
  );
  if (!asDialog) return Navigator.of(context).push(MaterialPageRoute<void>(builder: page));
  return showDialog<void>(
    context: context,
    builder: (dialog) => Dialog(
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: 520,
        height: (MediaQuery.sizeOf(dialog).height * 0.9).clamp(320, 760),
        child: page(dialog),
      ),
    ),
  );
}
