import 'package:dartssh2/dartssh2.dart' show SSHClient, SftpClient;
import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/file_browser.dart';
import '../ssh/shared_connection.dart';
import '../ssh/ssh_connector.dart' show ConnectionTarget;
import '../theme.dart';
import '../vault/host_settings.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'file_dialogs.dart';
import 'file_problem.dart';
import 'file_texts.dart';
import 'search_box.dart';

typedef OpenConnection = Future<SSHClient> Function(void Function(SSHClient client) opening, {required bool attended});

FileBrowser filesOver(
  OpenConnection connect, {
  Future<SftpClient?> Function()? shared,
  bool Function()? autoReconnect,
}) {
  var clients = <SSHClient>{};
  void close() {
    final old = clients;
    clients = {};
    for (final client in old) {
      client.close();
    }
  }

  late final FileBrowser browser;
  return browser = FileBrowser(
    () async {
      final mine = clients;
      final attended = browser.store.attended;
      if (await shared?.call() case final sftp?) return sftp;
      void opening(SSHClient client) => identical(mine, clients) ? mine.add(client) : client.close();
      try {
        final client = await connect(opening, attended: attended);
        opening(client);
        return await openSftpOn(client);
      } catch (_) {
        if (identical(mine, clients)) close();
        rethrow;
      }
    },
    onClose: close,
    autoReconnect: autoReconnect,
  );
}

typedef OpenServer = ({String label, FileBrowser Function() files});

class ServerPlaces {
  const ServerPlaces({
    required this.vault,
    required this.connect,
    this.autoReconnect,
    this.open = _none,
    this.targetOf,
    this.runInTerminal,
  });

  final Vault vault;
  final OpenConnection Function(HostEntry host) connect;
  final bool Function()? autoReconnect;
  final List<OpenServer> Function() open;
  final Future<ConnectionTarget?> Function(HostEntry host)? targetOf;
  final void Function(ConnectionTarget target, String command)? runInTerminal;

  static List<OpenServer> _none() => const [];

  ({FileBrowser browser, String title}) filesOf(HostEntry host) => (
    browser: filesOver(connect(host), autoReconnect: autoReconnect)
      ..terminalTarget = switch (targetOf) {
        final targetOf? => () => targetOf(host),
        null => null,
      },
    title: addressOf(host),
  );

  String addressOf(HostEntry host) => _addressIn(vault, host);

  Future<FilesSide?> pick(BuildContext context, {required String title}) async => switch (await showDialog<Object>(
    context: context,
    builder: (_) => _ServerPicker(vault: vault, open: open(), title: title),
  )) {
    final OpenServer server => (browser: server.files(), title: server.label),
    final HostEntry host => filesOf(host),
    _ => null,
  };
}

class HostField extends StatelessWidget {
  const HostField({super.key, required this.vault, required this.label, required this.host, required this.onChanged});

  final Vault vault;
  final String label;
  final HostEntry? host;
  final ValueChanged<HostEntry> onChanged;

  Future<void> _choose(BuildContext context) async {
    final chosen = await showDialog<Object>(
      context: context,
      builder: (_) => _ServerPicker(vault: vault, open: const [], title: label, chosen: host?.id),
    );
    if (chosen is HostEntry && context.mounted) onChanged(chosen);
  }

  @override
  Widget build(BuildContext context) => FormField<String>(
    validator: (_) => host == null ? AppLocalizations.of(context).fieldRequired : null,
    builder: (field) => InkWell(
      onTap: () => _choose(context),
      borderRadius: BorderRadius.circular(12),
      child: InputDecorator(
        isEmpty: host == null,
        decoration: InputDecoration(
          labelText: label,
          errorText: field.errorText,
          suffixIcon: const Icon(Icons.unfold_more_rounded, size: 20),
        ),
        child: switch (host) {
          null => null,
          final host => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(host.name, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 2),
              _HostPlace(vault: vault, host: host),
            ],
          ),
        },
      ),
    ),
  );
}

String _addressIn(Vault vault, HostEntry host) => withInheritedAddress(vault, host).label;

class _HostPlace extends StatelessWidget {
  const _HostPlace({required this.vault, required this.host});

  final Vault vault;
  final HostEntry host;

  @override
  Widget build(BuildContext context) => Text(
    [if (host.group.isNotEmpty) host.group, ltr(_addressIn(vault, host))].join('  ·  '),
    overflow: TextOverflow.ellipsis,
    style: TextStyle(color: context.colors.muted, fontSize: 12.5),
  );
}

class _ServerPicker extends StatefulWidget {
  const _ServerPicker({required this.vault, required this.open, required this.title, this.chosen});

  final Vault vault;
  final List<OpenServer> open;
  final String title;
  final String? chosen;

  @override
  State<_ServerPicker> createState() => _ServerPickerState();
}

class _ServerPickerState extends State<_ServerPicker> {
  var _query = '';

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final vault = widget.vault;
    final open = [
      for (final server in widget.open)
        if (matchesWords(_query, [server.label])) server,
    ];
    final hosts = [
      for (final host in vault.hosts)
        if (host.isSsh && matchesWords(_query, [host.name, host.group, _addressIn(vault, host), ...host.tags])) host,
    ];
    Widget heading(String text) => Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 4),
      child: Text(
        text,
        style: TextStyle(color: c.muted, fontSize: 12, fontWeight: FontWeight.w700),
      ),
    );
    return AlertDialog(
      title: Text(widget.title),
      contentPadding: const EdgeInsets.fromLTRB(8, 16, 8, 0),
      content: SizedBox(
        width: 420,
        height: 400,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SearchBox(
                fieldKey: const ValueKey('searchServers'),
                autofocus: Theme.of(context).platform != TargetPlatform.android,
                hint: t.searchServers,
                onChanged: (typed) => setState(() => _query = typed),
              ),
            ),
            const SizedBox(height: 4),
            Expanded(
              child: open.isEmpty && hosts.isEmpty
                  ? Center(
                      child: Text(
                        _query.trim().isEmpty ? t.copyToServerNone : t.noMatches,
                        style: TextStyle(color: c.muted),
                      ),
                    )
                  : ListView(
                      children: [
                        if (open.isNotEmpty) heading(t.openServers),
                        for (final server in open)
                          ListTile(
                            key: ValueKey('openServer-${server.label}'),
                            leading: Icon(Icons.terminal_rounded, color: c.brand),
                            title: Text(server.label, textDirection: TextDirection.ltr, textAlign: startOf(context)),
                            onTap: () => Navigator.pop(context, server),
                          ),
                        if (open.isNotEmpty && hosts.isNotEmpty) heading(t.savedServers),
                        for (final host in hosts)
                          ListTile(
                            key: ValueKey('copyTarget-${host.name}'),
                            leading: Icon(Icons.dns_outlined, color: c.brand),
                            title: Text(host.name),
                            subtitle: _HostPlace(vault: vault, host: host),
                            trailing: host.id == widget.chosen ? Icon(Icons.check_rounded, color: c.brand) : null,
                            onTap: () => Navigator.pop(context, host),
                          ),
                      ],
                    ),
            ),
          ],
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel))],
    );
  }
}

class FolderChooser extends StatefulWidget {
  const FolderChooser({super.key, required this.side});

  final FilesSide side;

  @override
  State<FolderChooser> createState() => _FolderChooserState();
}

class _FolderChooserState extends State<FolderChooser> {
  FolderBrowser get _browser => widget.side.browser;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _browser.path == null) _browser.start();
    });
  }

  Future<void> _newFolder() async {
    final t = AppLocalizations.of(context);
    final name = await askForName(context, title: t.newFolder, label: t.folderNameLabel, action: t.create);
    if (name != null) await _browser.createFolder(name);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return ListenableBuilder(
      listenable: _browser,
      builder: (context, _) {
        final folders = [
          for (final entry in _browser.entries)
            if (entry.isDirectory) entry,
        ];
        return Scaffold(
          appBar: AppBar(
            title: Text(t.chooseFolder),
            actions: [
              IconButton(
                tooltip: t.newFolder,
                onPressed: _browser.path == null ? null : _newFolder,
                icon: const Icon(Icons.create_new_folder_outlined),
              ),
              const SizedBox(width: 8),
            ],
          ),
          body: SafeArea(
            child: Column(
              children: [
                ListTile(
                  leading: IconButton(
                    key: const ValueKey('chooserUp'),
                    tooltip: t.parentFolder,
                    onPressed: _browser.atRoot ? null : _browser.up,
                    icon: const Icon(Icons.arrow_upward_rounded),
                  ),
                  contentPadding: const EdgeInsetsDirectional.only(start: 4, end: 16),
                  title: Text(
                    _browser.path ?? '',
                    textDirection: TextDirection.ltr,
                    textAlign: startOf(context),
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontFamily: 'JetBrainsMono', fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(widget.side.title, textDirection: TextDirection.ltr, textAlign: startOf(context)),
                ),
                Divider(height: 1, color: c.line),
                if (_browser.path != null) BrowserProblemBar(browser: _browser),
                if (_browser.loading) const LinearProgressIndicator(minHeight: 2),
                Expanded(
                  child: _browser.path == null
                      ? BrowserNotOpen(browser: _browser)
                      : folders.isEmpty
                      ? Center(
                          child: Text(t.noFoldersHere, style: TextStyle(color: c.muted)),
                        )
                      : ListView(
                          children: [
                            for (final folder in folders)
                              ListTile(
                                key: ValueKey('chooser-${folder.name}'),
                                leading: Icon(Icons.folder_rounded, color: c.brand),
                                title: Text(folder.name, textDirection: TextDirection.ltr, textAlign: startOf(context)),
                                onTap: () => _browser.open(folder.path),
                              ),
                          ],
                        ),
                ),
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      key: const ValueKey('chooseThisFolder'),
                      onPressed: _browser.path == null ? null : () => Navigator.pop(context, _browser.path),
                      child: Text(t.copyHere),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
