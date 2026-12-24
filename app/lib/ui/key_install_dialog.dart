import 'package:dartssh2/dartssh2.dart' show SSHClient;
import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/key_install.dart';
import '../ssh/ssh_connector.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'key_editor.dart' show busyLabel, dialogInsets;
import 'key_passphrase_dialog.dart';
import 'terminal_panel.dart' show connectProblemText;

/// Opens an authenticated connection to a saved host, as a session would.
typedef HostConnect = Future<SSHClient> Function(BuildContext context, HostEntry host);

/// Whether a saved host takes the key it signs in with, trying nothing else.
typedef KeyCheck = Future<bool> Function(BuildContext context, HostEntry host);

IdentityEntry? _groupIdentity(Vault vault, HostEntry host) =>
    vault.entry<IdentityEntry>(vault.effectiveGroup(host.group)?.identityId);

/// [host] signing in with [key] and nothing else, on its own: what its
/// group would add is written into it.
HostEntry hostSigningInWith(Vault vault, HostEntry host, KeyEntry key) {
  final group = vault.effectiveGroup(host.group);
  final identity = vault.entry<IdentityEntry>(host.identityId) ?? _groupIdentity(vault, host);
  final own = host.username.trim().isEmpty ? group?.username ?? '' : host.username;
  return HostEntry.fromJson(host.id, {
    ...host.dataJson(),
    'group': '',
    'username': identity?.username ?? own,
    'auth': HostAuth.key.name,
    'key_id': key.id,
    'identity_id': null,
    'jump_host_id': host.jumpHostId ?? group?.jumpHostId,
    'proxy_id': host.proxyId ?? group?.proxyId,
  });
}

Future<void> useKeyForHost(Vault vault, HostEntry host, KeyEntry key) {
  final identity = vault.entry<IdentityEntry>(host.identityId);
  return vault.put(
    HostEntry.fromJson(host.id, {
      ...host.dataJson(),
      'username': identity?.username ?? host.username,
      'auth': HostAuth.key.name,
      'key_id': key.id,
      'identity_id': null,
    }),
  );
}

Future<void> showInstallKey(
  BuildContext context,
  Vault vault,
  KeyEntry key,
  String publicKey, {
  required HostConnect connect,
  required KeyCheck check,
}) async {
  if (await keyPassphraseFor(context, vault, key) == null || !context.mounted) return;
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _InstallKey(vault: vault, keyEntry: key, publicKey: publicKey, connect: connect, check: check),
  );
}

enum _Stage { choosing, installing, checking, works, refused }

class _InstallKey extends StatefulWidget {
  const _InstallKey({
    required this.vault,
    required this.keyEntry,
    required this.publicKey,
    required this.connect,
    required this.check,
  });

  final Vault vault;
  final KeyEntry keyEntry;
  final String publicKey;
  final HostConnect connect;
  final KeyCheck check;

  @override
  State<_InstallKey> createState() => _InstallKeyState();
}

class _InstallKeyState extends State<_InstallKey> {
  late final _hosts = widget.vault.hosts.where((h) => h.isSsh).toList();
  late String? _hostId = _hosts.firstOrNull?.id;
  final _path = TextEditingController();
  var _stage = _Stage.choosing;
  String? _problem;

  HostEntry? get _host => widget.vault.entry<HostEntry>(_hostId);
  bool get _working => _stage == _Stage.installing || _stage == _Stage.checking;

  @override
  void dispose() {
    _path.dispose();
    super.dispose();
  }

  void _failed(String text) {
    if (!mounted) return;
    setState(() {
      _stage = _Stage.choosing;
      _problem = text;
    });
  }

  Future<void> _install() async {
    final host = _host;
    if (host == null) return;
    final t = AppLocalizations.of(context);
    setState(() {
      _stage = _Stage.installing;
      _problem = null;
    });
    SSHClient? client;
    try {
      client = await widget.connect(context, host);
      await installKey(client, widget.publicKey, path: _path.text);
    } on ConnectException catch (e) {
      return _failed(connectProblemText(t, e.problem));
    } on KeyInstallException catch (e) {
      return _failed([t.keyInstallFailed, if (e.detail.isNotEmpty) '\u2066${e.detail}\u2069'].join('\n'));
    } catch (_) {
      return _failed(t.keyInstallFailed);
    } finally {
      client?.close();
    }
    if (!mounted) return;
    setState(() => _stage = _Stage.checking);
    var works = false;
    try {
      works = await widget.check(context, hostSigningInWith(widget.vault, host, widget.keyEntry));
    } on ConnectException {
      works = false;
    }
    if (mounted) setState(() => _stage = works ? _Stage.works : _Stage.refused);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final host = _host;
    final done = _stage == _Stage.works || _stage == _Stage.refused;
    final groupIdentity = host == null || host.identityId != null ? null : _groupIdentity(widget.vault, host);
    final already = host != null && host.auth == HostAuth.key && host.keyId == widget.keyEntry.id;
    return AlertDialog(
      insetPadding: dialogInsets,
      title: Text(t.installKey),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: done ? _result(t, host!, groupIdentity: groupIdentity, already: already) : _choice(t),
          ),
        ),
      ),
      actions: done
          ? [
              TextButton(
                key: const ValueKey('installDone'),
                onPressed: () => Navigator.pop(context),
                child: Text(t.close),
              ),
              if (_stage == _Stage.works && groupIdentity == null && !already)
                FilledButton(
                  key: const ValueKey('useInstalledKey'),
                  onPressed: () async {
                    await useKeyForHost(widget.vault, host!, widget.keyEntry);
                    if (context.mounted) Navigator.pop(context);
                  },
                  child: Text(t.useKeyForHost),
                ),
            ]
          : [
              TextButton(onPressed: _working ? null : () => Navigator.pop(context), child: Text(t.cancel)),
              FilledButton(
                key: const ValueKey('installKeyButton'),
                onPressed: _working || host == null ? null : _install,
                child: busyLabel(_working, t.installKeyButton),
              ),
            ],
    );
  }

  List<Widget> _choice(AppLocalizations t) {
    final c = context.colors;
    if (_hosts.isEmpty) return [Text(t.installKeyNoHosts, style: TextStyle(color: c.muted, height: 1.4))];
    return [
      Text(t.installKeyHelp, style: TextStyle(color: c.muted, height: 1.4)),
      const SizedBox(height: 14),
      DropdownButtonFormField<String>(
        key: const ValueKey('installHost'),
        initialValue: _hostId,
        isExpanded: true,
        decoration: InputDecoration(labelText: t.installKeyOn),
        items: [for (final h in _hosts) DropdownMenuItem(value: h.id, child: Text(h.name))],
        onChanged: _working ? null : (v) => setState(() => _hostId = v),
      ),
      const SizedBox(height: 12),
      TextField(
        key: const ValueKey('installPath'),
        controller: _path,
        enabled: !_working,
        textDirection: TextDirection.ltr,
        autocorrect: false,
        style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13),
        decoration: InputDecoration(
          labelText: t.installKeyPath,
          hintText: '~/.ssh/authorized_keys',
          helperText: t.installKeyPathHelp,
          helperMaxLines: 3,
        ),
      ),
      if (_working) ...[
        const SizedBox(height: 12),
        Text(
          _stage == _Stage.installing ? t.installKeyAdding : t.installKeyChecking,
          key: const ValueKey('installProgress'),
          style: TextStyle(color: c.muted),
        ),
      ],
      if (_problem != null) ...[
        const SizedBox(height: 12),
        Text(
          _problem!,
          key: const ValueKey('installProblem'),
          style: TextStyle(color: c.danger, height: 1.4),
        ),
      ],
    ];
  }

  List<Widget> _result(AppLocalizations t, HostEntry host, {IdentityEntry? groupIdentity, required bool already}) {
    final c = context.colors;
    final works = _stage == _Stage.works;
    return [
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            works ? Icons.check_circle_outline_rounded : Icons.error_outline_rounded,
            color: works ? c.success : c.danger,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              works ? t.installKeyWorks(host.name) : t.installKeyRefused(host.name),
              key: ValueKey(works ? 'installWorks' : 'installRefused'),
              style: const TextStyle(height: 1.45),
            ),
          ),
        ],
      ),
      if (works && !already) ...[
        const SizedBox(height: 12),
        Text(
          groupIdentity == null ? t.useKeyForHostHelp : t.hostUsesGroupIdentity(groupIdentity.name),
          style: TextStyle(color: c.muted, height: 1.4),
        ),
      ],
    ];
  }
}
