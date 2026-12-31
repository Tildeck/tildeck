import 'dart:io' show FileSystemException;

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/known_hosts_file.dart';
import '../ssh/local_files.dart';
import '../theme.dart';
import '../vault/ansible_export.dart';
import '../vault/host_csv.dart';
import '../vault/host_import.dart';
import '../vault/import_source.dart';
import '../vault/imported_host.dart';
import '../vault/key_passphrases.dart';
import '../vault/vault.dart';
import 'cloud_accounts.dart';
import 'discovery_page.dart';
import 'file_drop.dart';
import 'file_texts.dart';
import 'form_section.dart';
import 'item_card.dart' show roomForNavigationButtons;
import 'key_passphrase_dialog.dart';
import 'page_or_dialog.dart';

Future<ImportResult?> showImportHosts(
  BuildContext context,
  Vault vault, {
  ImportSource source = const ImportSource(),
}) => showPageOrDialog(context, ({required asDialog}) => _ImportPage(vault: vault, source: source, asDialog: asDialog));

enum _From { computer, termius, file, putty, dropped }

class _ImportPage extends StatefulWidget {
  const _ImportPage({required this.vault, required this.source, required this.asDialog});

  final Vault vault;
  final ImportSource source;
  final bool asDialog;

  @override
  State<_ImportPage> createState() => _ImportPageState();
}

class _ImportPageState extends State<_ImportPage> {
  _From? _from;
  ImportFound? _found;
  var _serverKeys = const <ServerKey>[];
  var _chosenHosts = const <String>{};
  var _chosenKeys = const <String>{};
  var _chosenIdentities = const <String>{};
  var _keys = const <ImportedKey>[];
  var _identities = const <ImportedIdentity>[];
  var _snippets = const <ImportedSnippet>[];
  var _withSnippets = true;
  var _withServerKeys = true;
  var _withPasswords = false;
  var _busy = false;
  String? _saved;
  String? _problem;
  final _unlocked = <String, KeyUnlock>{};
  ImportResult? _result;

  late final _termiusOffered = widget.source.termiusOffered;

  @override
  void initState() {
    super.initState();
    if (widget.source.computerOffered) _read(_From.computer);
  }

  Future<ImportFound> _readDropped(List<String> paths) async {
    final files = [for (final path in paths) await droppedFile(path)];
    if (files.length == 1) return widget.source.readFile(files.single);
    return ImportFound.all([for (final file in files) (await widget.source.readFile(file)).orLeftOut(file.name)]);
  }

  Future<void> _read(_From from, {List<String> dropped = const []}) async {
    setState(() {
      _busy = true;
      _problem = null;
    });
    ImportFound? found;
    try {
      found = await switch (from) {
        _From.computer => widget.source.readComputer(),
        _From.termius => widget.source.readTermius(),
        _From.file => widget.source.pickFile(),
        _From.putty => widget.source.readPuttySessions(),
        _From.dropped => _readDropped(dropped),
      };
    } on Exception {
      if (!mounted) return;
      final t = AppLocalizations.of(context);
      setState(() => _problem = from == _From.termius ? t.importTermiusNotRead : t.importNotRead);
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted || (from == _From.file && found == null)) return;
    _from = from;
    _show(found);
  }

  void _show(ImportFound? found) {
    setState(() {
      _found = found;
      _saved = null;
      _serverKeys = found == null ? const [] : newServerKeys(widget.vault, found);
      _withPasswords = false;
      _withServerKeys = true;
      _chosenHosts = {for (final host in _newHosts) host.alias};
      _keys = found == null ? const [] : looseKeys(widget.vault, found);
      _identities = found == null ? const [] : looseIdentities(widget.vault, found);
      _chosenKeys = {for (final key in _keys) key.name};
      _chosenIdentities = {for (final identity in _identities) identity.name};
      _snippets = found == null ? const [] : newSnippets(widget.vault, found);
      _withSnippets = true;
    });
  }

  List<ImportedHost> get _hosts => _found?.hosts ?? const [];

  Iterable<ImportedHost> get _newHosts => _hosts.where((host) => !_isSaved(host));

  bool _isSaved(ImportedHost host) => savedHostLike(widget.vault, host, username: _found!.userOf(host)) != null;

  bool get _canImport =>
      _chosenHosts.isNotEmpty ||
      _chosenKeys.isNotEmpty ||
      _chosenIdentities.isNotEmpty ||
      (_withSnippets && _snippets.isNotEmpty) ||
      (_withServerKeys && _serverKeys.isNotEmpty);

  Future<KeyUnlock?> _unlockKey(String name, String privateKey) async {
    if (_unlocked[privateKey] case final unlocked?) return unlocked;
    if (!mounted) return null;
    setState(() => _busy = false);
    final unlock = await askPassphraseOf(context, name: name, privateKey: privateKey, canSkip: true);
    if (mounted) setState(() => _busy = true);
    if (unlock != null) _unlocked[privateKey] = unlock;
    return unlock;
  }

  Future<void> _import() async {
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      final result = await importFound(
        widget.vault,
        _found!,
        hosts: _chosenHosts,
        keys: _chosenKeys,
        identities: _chosenIdentities,
        snippets: _withSnippets,
        serverKeys: _withServerKeys,
        passwords: _withPasswords,
        readKeyFile: widget.source.readKeyFile,
        unlockKey: _unlockKey,
      );
      if (mounted) setState(() => _result = result);
    } on FileSystemException {
      if (mounted) setState(() => _problem = AppLocalizations.of(context).importNotSaved);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveCsv(String name, String text, String Function(String path) saved) {
    const readAsUtf8InExcel = '\uFEFF';
    return _saveFile(name, '$readAsUtf8InExcel$text', saved);
  }

  Future<void> _saveFile(String name, String text, String Function(String path) saved) async {
    setState(() => _problem = _saved = null);
    try {
      final kept = await saveTextFile(widget.source.files, name, text);
      if (mounted && kept != null) setState(() => _saved = saved(kept));
    } on Exception {
      if (mounted) setState(() => _problem = AppLocalizations.of(context).fileNotSaved);
    }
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
      body: result == null
          ? FileDrop(
              label: t.dropToImport,
              onDropped: (paths) {
                if (!_busy && paths.isNotEmpty) _read(_From.dropped, dropped: paths);
              },
              child: _page(_choices(context, t)),
            )
          : _page([_ImportReport(result)]),
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_problem case final problem?) _Problem(problem),
          FormFooter(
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
        ],
      ),
    );
  }

  Widget _page(List<Widget> children) =>
      ListView(padding: EdgeInsets.fromLTRB(20, 12, 20, 24 + roomForNavigationButtons(context)), children: children);

  List<Widget> _choices(BuildContext context, AppLocalizations t) {
    final c = context.colors;
    final muted = TextStyle(color: c.muted, height: 1.45);
    return [
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (widget.source.computerOffered)
            _sourceButton('importComputer', Icons.computer_rounded, t.importThisComputer, _From.computer),
          if (_termiusOffered) _sourceButton('importTermius', Icons.move_down_rounded, t.importTermius, _From.termius),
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
      else if (_from != null)
        ..._foundItems(t, muted),
      const SizedBox(height: 14),
      FormFold(
        key: const ValueKey('importSheet'),
        icon: Icons.table_chart_outlined,
        title: t.importSheetTitle,
        summary: '',
        open: !widget.source.computerOffered,
        children: [
          Text(t.importSheetBody, style: muted),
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
              : () => _saveCsv('tildeck-hosts.csv', hostsToCsv(widget.vault), t.hostsExported),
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
        : found.hosts.isEmpty && _keys.isEmpty && _identities.isEmpty && _snippets.isEmpty && _serverKeys.isEmpty
        ? switch (_from) {
            _From.computer => t.importNothingInFolder,
            _From.termius => t.importNothingInTermius,
            _ => t.importNothingFound,
          }
        : null;
    if (found?.unlock case final unlock?) {
      return [_ProtectedBackup(key: ObjectKey(found), unlock: unlock, onOpened: _show)];
    }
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
      if (_keys.isNotEmpty) ...[
        FormSectionTitle(t.keysTitle),
        for (final key in _keys)
          _checkbox(
            'importKey-${key.name}',
            key.name,
            isChosen: _chosenKeys.contains(key.name),
            toggle: () => _chosenKeys = _toggled(_chosenKeys, key.name),
          ),
      ],
      if (_identities.isNotEmpty) ...[
        FormSectionTitle(t.identitiesTitle),
        for (final identity in _identities)
          _checkbox(
            'importIdentity-${identity.name}',
            identity.name,
            isChosen: _chosenIdentities.contains(identity.name),
            toggle: () => _chosenIdentities = _toggled(_chosenIdentities, identity.name),
          ),
      ],
      if (_snippets.isNotEmpty || _serverKeys.isNotEmpty || found.hasPasswords) const SizedBox(height: 14),
      if (_snippets.isNotEmpty)
        SwitchListTile(
          key: const ValueKey('importSnippets'),
          contentPadding: EdgeInsets.zero,
          title: Text(t.importSnippets(_snippets.length)),
          value: _withSnippets,
          onChanged: (v) => setState(() => _withSnippets = v),
        ),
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
          subtitle: _from == _From.termius ? null : Text(t.importPasswordsHelp, style: muted),
          value: _withPasswords,
          onChanged: (v) => setState(() => _withPasswords = v),
        ),
      _UnusableItems(found.unusable),
    ];
  }

  Widget _checkbox(String key, String label, {required bool isChosen, required VoidCallback toggle}) =>
      CheckboxListTile(
        key: ValueKey(key),
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        title: Text(label),
        value: isChosen,
        onChanged: (_) => setState(toggle),
      );

  static Set<String> _toggled(Set<String> names, String name) =>
      names.contains(name) ? {...names.where((n) => n != name)} : {...names, name};

  Widget _hostTile(AppLocalizations t, ImportedHost host) {
    final c = context.colors;
    final saved = _isSaved(host);
    final user = _found!.userOf(host);
    final port = host.portOrUsual == (host.telnet ? 23 : 22) ? '' : ':${host.portOrUsual}';
    final details = [
      if (host.telnet) 'Telnet',
      if (host.group.isNotEmpty) host.group,
      if (host.signInKey?.name ?? host.identityFiles.map(fileNameOf).firstOrNull case final key?) t.importKeyFile(key),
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

class _ProtectedBackup extends StatefulWidget {
  const _ProtectedBackup({super.key, required this.unlock, required this.onOpened});

  final Future<ImportFound?> Function(String password) unlock;
  final void Function(ImportFound found) onOpened;

  @override
  State<_ProtectedBackup> createState() => _ProtectedBackupState();
}

class _ProtectedBackupState extends State<_ProtectedBackup> {
  final _password = TextEditingController();
  var _opening = false;
  var _wrong = false;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _open() async {
    if (_password.text.isEmpty || _opening) return;
    setState(() => _opening = true);
    final found = await widget.unlock(_password.text);
    if (!mounted) return;
    if (found != null) return widget.onOpened(found);
    setState(() {
      _opening = false;
      _wrong = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(t.importBackupPassword, style: TextStyle(color: context.colors.muted, height: 1.45)),
          const SizedBox(height: 14),
          TextField(
            key: const ValueKey('backupPassword'),
            controller: _password,
            obscureText: true,
            textDirection: TextDirection.ltr,
            enabled: !_opening,
            onChanged: (_) => setState(() => _wrong = false),
            onSubmitted: (_) => _open(),
            decoration: InputDecoration(
              labelText: t.passwordLabel,
              errorText: _wrong ? t.importBackupPasswordWrong : null,
            ),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.tonal(
              key: const ValueKey('openBackup'),
              onPressed: _opening || _password.text.isEmpty ? null : _open,
              child: Text(t.importOpenBackup),
            ),
          ),
        ],
      ),
    );
  }
}

class _Problem extends StatelessWidget {
  const _Problem(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      key: const ValueKey('importProblem'),
      color: Color.alphaBlend(c.danger.withValues(alpha: 0.1), c.surface),
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline_rounded, size: 18, color: c.danger),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: const TextStyle(height: 1.4))),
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
          (Icons.badge_outlined, result.identities, t.importAddedIdentities),
          (Icons.code_rounded, result.snippets, t.importAddedSnippets),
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
        if (result.agentForwardingLeftOff.isNotEmpty)
          _ReportPart(
            icon: Icons.key_off_outlined,
            color: c.muted,
            title: t.importAgentForwardingLeftOff(result.agentForwardingLeftOff.length),
            names: result.agentForwardingLeftOff,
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
        for (final MapEntry(key: issue, value: names) in _namesByIssue.entries)
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 34, bottom: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(joinedNames(names), style: const TextStyle(fontWeight: FontWeight.w600)),
                Text(_reason(t, issue), style: TextStyle(color: c.muted, height: 1.4)),
              ],
            ),
          ),
      ],
    );
  }

  Map<ImportIssue, List<String>> get _namesByIssue {
    final names = <ImportIssue, List<String>>{};
    for (final (:name, :issue) in items) {
      (names[issue] ??= []).add(name);
    }
    return names;
  }

  static String _reason(AppLocalizations t, ImportIssue issue) => switch (issue) {
    ImportIssue.keyFileMissing => t.importKeyFileMissing,
    ImportIssue.keyUnreadable => t.importKeyUnreadable,
    ImportIssue.sessionKind => t.importSessionKind,
    ImportIssue.inPuttySession => t.importInPuttySession,
    ImportIssue.proxyKind => t.importProxyKind,
    ImportIssue.passwordLeftOut => t.importPasswordLeftOut,
    ImportIssue.passwordProtected => t.importPasswordProtected,
    ImportIssue.nothingFound => t.importNothingFound,
    ImportIssue.tunnel => t.importTunnel,
    ImportIssue.buttons => t.importButtons,
    ImportIssue.includeMissing => t.importIncludeMissing,
    ImportIssue.hiddenServerNames => t.importHiddenNames,
    ImportIssue.otherKeyTrusted => t.importOtherKeyTrusted,
    ImportIssue.ansibleVault => t.importAnsibleVault,
    ImportIssue.ansibleTemplate => t.importAnsibleTemplate,
    ImportIssue.ansibleConnection => t.importAnsibleConnection,
    ImportIssue.ansibleRange => t.importAnsibleRange,
    ImportIssue.signInIncomplete => t.importSignInIncomplete,
    ImportIssue.telnetBesideSsh => t.importTelnetBesideSsh,
    ImportIssue.termiusUnreadable => t.importTermiusUnreadable,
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
                  child: Text(joinedNames(names), style: TextStyle(color: context.colors.muted, height: 1.4)),
                ),
            ],
          ),
        ),
      ],
    ),
  );
}
