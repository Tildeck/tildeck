import 'package:flutter/material.dart';

import '../discovery/network_search.dart';
import '../l10n/app_localizations.dart';
import '../ssh/quick_target.dart';
import '../theme.dart';
import '../vault/host_folders.dart';
import '../vault/host_settings.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'form_section.dart';
import 'group_dialogs.dart';
import 'item_card.dart' show roomForNavigationButtons;
import 'page_or_dialog.dart';
import 'quick_connect.dart' show quickHost;

Future<void> showDiscovery(BuildContext context, Vault vault, {ValueChanged<HostEntry>? onConnect}) => showPageOrDialog(
  context,
  ({required asDialog}) => DiscoveryPage(vault: vault, asDialog: asDialog, onConnect: onConnect),
);

class DiscoveryPage extends StatefulWidget {
  const DiscoveryPage({
    super.key,
    required this.vault,
    this.asDialog = false,
    this.onConnect,
    this.findNetworks = findLocalNetworks,
    this.searchIn = NetworkSearch.new,
  });

  final Vault vault;
  final bool asDialog;
  final ValueChanged<HostEntry>? onConnect;
  final Future<List<LocalNetwork>> Function() findNetworks;
  final NetworkSearch Function(LocalNetwork network) searchIn;

  @override
  State<DiscoveryPage> createState() => _DiscoveryPageState();
}

class _DiscoveryPageState extends State<DiscoveryPage> {
  final _username = TextEditingController();
  final _group = TextEditingController();
  List<LocalNetwork>? _networks;
  LocalNetwork? _network;
  NetworkSearch? _search;
  final _chosen = <String>{};

  @override
  void initState() {
    super.initState();
    _findNetworks();
  }

  @override
  void dispose() {
    _search?.stop();
    _username.dispose();
    _group.dispose();
    super.dispose();
  }

  Future<void> _findNetworks() async {
    final networks = await widget.findNetworks();
    if (!mounted) return;
    setState(() {
      _networks = networks;
      _network = networks.where((n) => n.label == _network?.label).firstOrNull ?? networks.firstOrNull;
    });
  }

  Future<void> _start() async {
    await _findNetworks();
    final network = _network;
    if (!mounted || network == null) return;
    final search = widget.searchIn(network);
    setState(() {
      _search?.stop();
      _search = search;
      _chosen.clear();
    });
    await search.run();
  }

  bool _isSaved(FoundServer server) => widget.vault.hosts.any(
    (host) =>
        host.host == server.address &&
        withInheritedAddress(widget.vault, host).port == server.port &&
        isReachedDirectly(widget.vault, host),
  );

  Future<void> _add(NetworkSearch search) async {
    final t = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final hosts = [
      for (final server in search.servers)
        if (_chosen.contains(server.id))
          HostEntry(
            id: widget.vault.newId(),
            name: search.nameOf(server).isEmpty ? server.address : search.nameOf(server),
            group: canonicalGroup(_group.text),
            host: server.address,
            port: server.port,
            username: _username.text.trim(),
            createdAt: DateTime.now(),
          ),
    ];
    await widget.vault.putAll(hosts);
    messenger.showSnackBar(SnackBar(content: Text(t.importAddedHosts(hosts.length))));
    navigator.pop();
  }

  void _connect(NetworkSearch search, FoundServer server) {
    final name = search.nameOf(server);
    final host = quickHost(
      widget.vault,
      QuickTarget(host: server.address, port: server.port, username: _username.text.trim()),
      directOnly: true,
    );
    final saved = widget.vault.entry<HostEntry>(host.id) != null;
    Navigator.of(context).pop();
    widget.onConnect!(saved || name.isEmpty ? host : host.copyWith(name: name));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.vault, _search]),
    builder: (context, _) {
      final t = AppLocalizations.of(context);
      final search = _search;
      final running = search?.running ?? false;
      final found = search?.servers ?? const <FoundServer>[];
      return Scaffold(
        appBar: pageOrDialogBar(context, t.discoverTitle, asDialog: widget.asDialog),
        body: ListView(
          padding: EdgeInsets.fromLTRB(20, 12, 20, 24 + roomForNavigationButtons(context)),
          children: [
            Text(t.discoverIntro, style: TextStyle(color: context.colors.muted, height: 1.5)),
            const SizedBox(height: 16),
            ..._controls(t, running: running),
            if (search != null) ..._results(t, search, found),
          ],
        ),
        bottomNavigationBar: found.isEmpty
            ? null
            : FormFooter(
                children: [
                  FilledButton(
                    key: const ValueKey('discoverAdd'),
                    onPressed: _chosen.isEmpty ? null : () => _add(search!),
                    child: Text(t.discoverAdd(_chosen.length)),
                  ),
                ],
              ),
      );
    },
  );

  List<Widget> _controls(AppLocalizations t, {required bool running}) {
    final networks = _networks;
    if (networks == null) return const [];
    return [
      if (networks.isEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Text(t.discoverNoNetwork, key: const ValueKey('discoverNoNetwork')),
        ),
      if (networks.length > 1) ...[
        DropdownButtonFormField<String>(
          key: const ValueKey('discoverNetwork'),
          initialValue: _network?.label,
          isExpanded: true,
          decoration: InputDecoration(labelText: t.discoverNetwork, contentPadding: context.shape.choicePadding),
          items: [
            for (final network in networks)
              DropdownMenuItem(
                value: network.label,
                child: Text('\u2066${network.label}\u2069  ${network.interface}', overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: running
              ? null
              : (label) => setState(() => _network = networks.firstWhere((network) => network.label == label)),
        ),
        const SizedBox(height: 14),
      ],
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: running
            ? OutlinedButton.icon(
                key: const ValueKey('discoverStop'),
                icon: const Icon(Icons.stop_rounded, size: 18),
                label: Text(t.discoverStop),
                onPressed: _search!.stop,
              )
            : (_search == null ? FilledButton.icon : OutlinedButton.icon)(
                key: const ValueKey('discoverStart'),
                icon: const Icon(Icons.search_rounded, size: 18),
                label: Text(_search == null ? t.discoverStart : t.discoverAgain),
                onPressed: _start,
              ),
      ),
    ];
  }

  List<Widget> _results(AppLocalizations t, NetworkSearch search, List<FoundServer> found) {
    final c = context.colors;
    return [
      const SizedBox(height: 14),
      LinearProgressIndicator(value: search.done / search.total, borderRadius: BorderRadius.circular(4)),
      const SizedBox(height: 6),
      Text(
        t.discoverProgress(search.done, search.total),
        key: const ValueKey('discoverProgress'),
        style: TextStyle(color: c.muted, fontSize: 12.5),
      ),
      if (!search.running && found.isEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 18),
          child: Text(
            t.discoverNothing('\u2066${search.network.label}\u2069'),
            key: const ValueKey('discoverNothing'),
            style: TextStyle(color: c.muted, height: 1.5),
          ),
        ),
      if (found.isNotEmpty) ...[
        const SizedBox(height: 10),
        for (final server in found) _tile(t, search, server),
        FormSectionTitle(t.discoverNewHosts),
        TextField(
          key: const ValueKey('discoverUsername'),
          controller: _username,
          autocorrect: false,
          textDirection: TextDirection.ltr,
          decoration: InputDecoration(labelText: t.usernameLabel, helperText: t.discoverUserHelp, helperMaxLines: 3),
        ),
        const SizedBox(height: 14),
        GroupField(fieldKey: const ValueKey('discoverGroup'), vault: widget.vault, controller: _group),
      ],
    ];
  }

  Widget _tile(AppLocalizations t, NetworkSearch search, FoundServer server) {
    final muted = TextStyle(color: context.colors.muted, fontSize: 12.5);
    final name = search.nameOf(server);
    final address = server.port == 22 ? server.address : server.id;
    final saved = _isSaved(server);
    Widget latin(String text, TextStyle style) => Align(
      alignment: AlignmentDirectional.centerStart,
      child: Text(text, textDirection: TextDirection.ltr, overflow: TextOverflow.ellipsis, style: style),
    );
    return CheckboxListTile(
      key: ValueKey('discovered-${server.id}'),
      contentPadding: EdgeInsets.zero,
      controlAffinity: ListTileControlAffinity.leading,
      value: _chosen.contains(server.id),
      secondary: widget.onConnect == null
          ? null
          : TextButton(
              key: ValueKey('connect-${server.id}'),
              onPressed: () => _connect(search, server),
              child: Text(t.connectButton),
            ),
      onChanged: saved ? null : (on) => setState(() => on == true ? _chosen.add(server.id) : _chosen.remove(server.id)),
      title: latin(name.isEmpty ? address : name, const TextStyle(fontWeight: FontWeight.w700)),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          latin(name.isEmpty ? server.banner : '$address  ${server.banner}', muted),
          if (saved) Text(t.importAlreadySaved, style: muted),
        ],
      ),
    );
  }
}
