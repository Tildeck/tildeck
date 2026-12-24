import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/known_hosts_file.dart';
import '../theme.dart';
import '../vault/ansible_export.dart';
import '../vault/host_csv.dart';
import '../vault/host_import.dart';
import '../vault/import_source.dart';
import '../vault/imported_host.dart';
import '../vault/vault.dart';
import 'cloud_accounts.dart';
import 'desktop_sidebar.dart' show isDesktopLayout;
import 'discovery_page.dart';
import 'form_section.dart';

Future<ImportResult?> showImportHosts(BuildContext context, Vault vault, {ImportSource source = const ImportSource()}) {
  final desktop = isDesktopLayout(context);
  final page = _ImportPage(vault: vault, source: source, asDialog: desktop);
  if (!desktop) return Navigator.of(context).push(MaterialPageRoute<ImportResult>(builder: (_) => page));
  return showDialog<ImportResult>(
    context: context,
    builder: (dialog) => Dialog(
      clipBehavior: Clip.antiAlias,
      child: SizedBox(width: 620, height: (MediaQuery.sizeOf(dialog).height * 0.85).clamp(320, 760), child: page),
    ),
  );
}

enum _From { computer, file, putty }

class _ImportPage extends StatefulWidget {
  const _ImportPage({required this.vault, required this.source, required this.asDialog});

  final Vault vault;
  final ImportSource source;
  final bool asDialog;

  @override
  State<_ImportPage> createState() => _ImportPageState();
}

class _ImportPageState extends State<_ImportPage> {
  var _from = _From.computer;
  ImportFound? _found;
  var _serverKeys = const <ServerKey>[];
  var _chosenHosts = const <String>{};
  var _chosenKeys = const <String>{};
  var _withServerKeys = true;
  var _withPasswords = false;
  var _busy = true;
  String? _saved;
  ImportResult? _result;

  @override
  void initState() {
    super.initState();
    _read(_From.computer);
  }

  Future<void> _read(_From from) async {
    setState(() => _busy = true);
    ImportFound? found;
    try {
      found = await switch (from) {
        _From.computer => widget.source.readComputer(),
        _From.file => widget.source.pickFile(),
        _From.putty => widget.source.readPuttySessions(),
      };
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted || (from == _From.file && found == null)) return;
    setState(() {
      _from = from;
      _found = found;
      _saved = null;
      _serverKeys = found == null ? const [] : newServerKeys(widget.vault, found);
      _withPasswords = false;
      _withServerKeys = true;
      _chosenHosts = {for (final host in _newHosts) host.alias};
      _chosenKeys = {for (final key in found?.keys ?? const <ImportedKey>[]) key.name};
    });
  }

  List<ImportedHost> get _hosts => _found?.hosts ?? const [];

  Iterable<ImportedHost> get _newHosts => _hosts.where((host) => !_isSaved(host));

  bool _isSaved(ImportedHost host) => savedHostLike(widget.vault, host, widget.source.defaultUser) != null;

  bool get _canImport =>
      _chosenHosts.isNotEmpty || _chosenKeys.isNotEmpty || (_withServerKeys && _serverKeys.isNotEmpty);

  Future<void> _import() async {
    setState(() => _busy = true);
    try {
      final result = await importFound(
        widget.vault,
        _found!,
        hosts: _chosenHosts,
        keys: _chosenKeys,
        serverKeys: _withServerKeys,
        passwords: _withPasswords,
        readKeyFile: widget.source.readKeyFile,
        defaultUser: widget.source.defaultUser,
      );
      if (mounted) setState(() => _result = result);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveCsv(String name, String text, String Function(String path) saved) {
    const readAsUtf8InExcel = '\uFEFF';
    return _saveFile(name, '$readAsUtf8InExcel$text', saved);
  }

  Future<void> _saveFile(String name, String text, String Function(String path) saved) async {
    final file = await widget.source.files.downloadTarget(name);
    await file.writeAsString(text, flush: true);
    final kept = await widget.source.files.keep(file, name);
    if (mounted && kept != null) setState(() => _saved = saved(kept));
  }

  void _openInstead(Future<void> Function(BuildContext context, Vault vault) open) {
    final navigator = Navigator.of(context)..pop();
    open(navigator.context, widget.vault);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final result = _result;
    return Scaffold(
      appBar: AppBar(
        title: Text(result == null ? t.importExportTitle : t.importFinished),
        automaticallyImplyLeading: !widget.asDialog,
        actions: [
          if (widget.asDialog)
            IconButton(
              tooltip: t.close,
              icon: const Icon(Icons.close_rounded),
              onPressed: () => Navigator.pop(context, result),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        children: result == null ? _choices(context, t) : [_ImportReport(result)],
      ),
      bottomNavigationBar: FormFooter(
        children: [
          if (result != null)
            FilledButton(
              key: const ValueKey('importDone'),
              onPressed: () => Navigator.pop(context, result),
              child: Text(t.done),
            )
          else
            FilledButton(
              key: const ValueKey('importHostsConfirm'),
              onPressed: _busy || !_canImport ? null : _import,
              child: Text(_chosenHosts.isEmpty ? t.importAction : t.importCount(_chosenHosts.length)),
            ),
        ],
      ),
    );
  }

  List<Widget> _choices(BuildContext context, AppLocalizations t) {
    final c = context.colors;
    final muted = TextStyle(color: c.muted, height: 1.45);
    return [
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          _sourceButton('importComputer', Icons.computer_rounded, t.importThisComputer, _From.computer),
          if (widget.source.puttyOffered) _sourceButton('importPutty', Icons.dns_outlined, t.importPutty, _From.putty),
          _sourceButton('importPickFile', Icons.folder_open_outlined, t.importChooseFile, _From.file),
          _elsewhereButton('importCloud', Icons.cloud_outlined, t.importCloud, showCloudAccounts),
          _elsewhereButton('importNetwork', Icons.lan_outlined, t.importNetwork, showDiscovery),
        ],
      ),
      const SizedBox(height: 10),
      Text(t.importIntro, style: muted.copyWith(fontSize: 12.5)),
      if (_busy)
        const Padding(
          padding: EdgeInsets.all(32),
          child: Center(child: CircularProgressIndicator()),
        )
      else
        ..._foundItems(t, muted),
      const SizedBox(height: 14),
      FormFold(
        key: const ValueKey('importMove'),
        icon: Icons.move_down_rounded,
        title: t.importMoveTitle,
        summary: '',
        children: [
          Text(t.importMoveBody, style: muted),
          const SizedBox(height: 12),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton.icon(
              key: const ValueKey('importTemplate'),
              icon: const Icon(Icons.table_chart_outlined, size: 18),
              label: Text(t.importTemplate),
              onPressed: () => _saveCsv('tildeck-hosts-template.csv', hostsCsvTemplate, t.importTemplateSaved),
            ),
          ),
        ],
      ),
      const SizedBox(height: 14),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: TextButton.icon(
          key: const ValueKey('exportHostsCsv'),
          icon: const Icon(Icons.upload_file_outlined, size: 18),
          label: Text(t.exportHostsCsv),
          onPressed: _busy || widget.vault.hosts.isEmpty
              ? null
              : () => _saveCsv('tildeck-hosts.csv', hostsToCsv(widget.vault.hosts), t.hostsExported),
        ),
      ),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: TextButton.icon(
          key: const ValueKey('exportHostsAnsible'),
          icon: const Icon(Icons.upload_file_outlined, size: 18),
          label: Text(t.exportHostsAnsible),
          onPressed: _busy || !widget.vault.hosts.any((host) => host.isSsh)
              ? null
              : () => _saveFile('tildeck-hosts.ini', hostsToAnsibleInventory(widget.vault), t.hostsExported),
        ),
      ),
      if (_saved != null) Text(_saved!, key: const ValueKey('csvSaved'), style: muted),
    ];
  }

  Widget _sourceButton(String key, IconData icon, String label, _From from) => ChoiceChip(
    key: ValueKey(key),
    avatar: Icon(icon, size: 18, color: context.colors.brand),
    showCheckmark: false,
    label: Text(label),
    selected: _from == from,
    onSelected: _busy ? null : (_) => _read(from),
  );

  Widget _elsewhereButton(
    String key,
    IconData icon,
    String label,
    Future<void> Function(BuildContext context, Vault vault) open,
  ) => ActionChip(
    key: ValueKey(key),
    avatar: Icon(icon, size: 18, color: context.colors.brand),
    label: Text(label),
    onPressed: _busy ? null : () => _openInstead(open),
  );

  List<Widget> _foundItems(AppLocalizations t, TextStyle muted) {
    final found = _found;
    final nothing = found == null
        ? t.importNoConfig
        : found.passwordProtected
        ? t.importPasswordProtected
        : found.hosts.isEmpty && found.keys.isEmpty && _serverKeys.isEmpty
        ? t.importNothingFound
        : null;
    if (found == null || nothing != null) {
      return [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 18),
          child: Text(nothing!, key: const ValueKey('importEmpty'), style: muted),
        ),
        if (found != null) _UnusableItems(found.unusable),
      ];
    }
    return [
      if (found.hosts.isNotEmpty) ...[
        FormSectionTitle(t.hostsTitle),
        if (_newHosts.length > 1)
          CheckboxListTile(
            key: const ValueKey('importAll'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            tristate: true,
            title: Text(t.selectAll),
            value: _chosenHosts.isEmpty
                ? false
                : _chosenHosts.length == _newHosts.length
                ? true
                : null,
            onChanged: (_) => setState(
              () => _chosenHosts = _chosenHosts.length == _newHosts.length
                  ? const {}
                  : {for (final host in _newHosts) host.alias},
            ),
          ),
        for (final host in found.hosts) _hostTile(t, host),
      ],
      if (found.keys.isNotEmpty) ...[
        FormSectionTitle(t.keysTitle),
        for (final key in found.keys)
          CheckboxListTile(
            key: ValueKey('importKey-${key.name}'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(key.name),
            value: _chosenKeys.contains(key.name),
            onChanged: (_) => setState(() => _chosenKeys = _toggled(_chosenKeys, key.name)),
          ),
      ],
      if (_serverKeys.isNotEmpty || found.hasPasswords) const SizedBox(height: 14),
      if (_serverKeys.isNotEmpty)
        SwitchListTile(
          key: const ValueKey('importServerKeys'),
          contentPadding: EdgeInsets.zero,
          title: Text(t.importServerKeys(_serverKeys.length)),
          subtitle: Text(t.importServerKeysHelp, style: muted),
          value: _withServerKeys,
          onChanged: (v) => setState(() => _withServerKeys = v),
        ),
      if (found.hasPasswords)
        SwitchListTile(
          key: const ValueKey('importPasswords'),
          contentPadding: EdgeInsets.zero,
          title: Text(t.importPasswords),
          subtitle: Text(t.importPasswordsHelp, style: muted),
          value: _withPasswords,
          onChanged: (v) => setState(() => _withPasswords = v),
        ),
      _UnusableItems(found.unusable),
    ];
  }

  static Set<String> _toggled(Set<String> names, String name) =>
      names.contains(name) ? {...names.where((n) => n != name)} : {...names, name};

  Widget _hostTile(AppLocalizations t, ImportedHost host) {
    final c = context.colors;
    final saved = _isSaved(host);
    final user = host.user ?? (host.telnet ? '' : widget.source.defaultUser);
    final port = host.portOrUsual == (host.telnet ? 23 : 22) ? '' : ':${host.portOrUsual}';
    final details = [
      if (host.telnet) 'Telnet',
      if (host.group.isNotEmpty) host.group,
      if (host.identityFiles.isNotEmpty) t.importKeyFile(fileNameOf(host.identityFiles.first)),
      if (host.jumps.isNotEmpty) t.importThrough(host.jumps.join(', ')),
      if (host.proxy != null) t.importThrough(host.proxy!.host),
    ].join(' · ');
    return CheckboxListTile(
      key: ValueKey('import-${host.alias}'),
      contentPadding: EdgeInsets.zero,
      controlAffinity: ListTileControlAffinity.leading,
      value: !saved && _chosenHosts.contains(host.alias),
      onChanged: saved ? null : (_) => setState(() => _chosenHosts = _toggled(_chosenHosts, host.alias)),
      title: Text(host.alias, style: const TextStyle(fontWeight: FontWeight.w700)),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${user.isEmpty ? '' : '$user@'}${host.address}$port',
            textDirection: TextDirection.ltr,
            textAlign: Directionality.of(context) == TextDirection.rtl ? TextAlign.right : TextAlign.left,
            style: TextStyle(color: c.muted),
          ),
          if (saved || details.isNotEmpty)
            Text(saved ? t.importAlreadySaved : details, style: TextStyle(color: c.muted, fontSize: 12.5)),
        ],
      ),
    );
  }
}

class _ImportReport extends StatelessWidget {
  const _ImportReport(this.result);

  final ImportResult result;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return Column(
      key: const ValueKey('importResult'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (result.addedNothing) Text(t.importAddedNothing, style: const TextStyle(fontWeight: FontWeight.w700)),
        for (final (icon, names, title) in [
          (Icons.dns_outlined, result.hosts, t.importAddedHosts),
          (Icons.alt_route_rounded, result.jumpHosts, t.importAddedJumpHosts),
          (Icons.key_rounded, result.keys, t.importAddedKeys),
          (Icons.swap_horiz_rounded, result.forwards, t.importAddedForwards),
          (Icons.public_rounded, result.proxies, t.importAddedProxies),
        ])
          if (names.isNotEmpty) _ReportPart(icon: icon, color: c.success, title: title(names.length), names: names),
        if (result.trustedServers > 0)
          _ReportPart(
            icon: Icons.verified_user_outlined,
            color: c.success,
            title: t.importTrustedServers(result.trustedServers),
          ),
        if (result.alreadySaved.isNotEmpty)
          _ReportPart(
            icon: Icons.done_all_rounded,
            color: c.muted,
            title: t.importSkippedSaved(result.alreadySaved.length),
            names: result.alreadySaved,
          ),
        _UnusableItems(result.unusable),
      ],
    );
  }
}

class _UnusableItems extends StatelessWidget {
  const _UnusableItems(this.items);

  final List<Unusable> items;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ReportPart(icon: Icons.error_outline_rounded, color: c.danger, title: t.importUnusable(items.length)),
        for (final (:name, :issue) in items)
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 34, bottom: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
                Text(_reason(t, issue), style: TextStyle(color: c.muted, height: 1.4)),
              ],
            ),
          ),
      ],
    );
  }

  static String _reason(AppLocalizations t, ImportIssue issue) => switch (issue) {
    ImportIssue.keyFileMissing => t.importKeyFileMissing,
    ImportIssue.keyUnreadable => t.importKeyUnreadable,
    ImportIssue.sessionKind => t.importSessionKind,
    ImportIssue.proxyKind => t.importProxyKind,
    ImportIssue.tunnel => t.importTunnel,
    ImportIssue.includeMissing => t.importIncludeMissing,
    ImportIssue.hiddenServerNames => t.importHiddenNames,
    ImportIssue.otherKeyTrusted => t.importOtherKeyTrusted,
    ImportIssue.ansibleVault => t.importAnsibleVault,
    ImportIssue.ansibleTemplate => t.importAnsibleTemplate,
    ImportIssue.ansibleConnection => t.importAnsibleConnection,
    ImportIssue.ansibleRange => t.importAnsibleRange,
  };
}

class _ReportPart extends StatelessWidget {
  const _ReportPart({required this.icon, required this.color, required this.title, this.names = const []});

  final IconData icon;
  final Color color;
  final String title;
  final List<String> names;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 6, bottom: 12),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 20, color: color),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
              if (names.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(names.join(', '), style: TextStyle(color: context.colors.muted, height: 1.4)),
                ),
            ],
          ),
        ),
      ],
    ),
  );
}
