import 'package:dartssh2/dartssh2.dart' show SSHClient;
import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/key_install.dart';
import '../ssh/ssh_connector.dart';
import '../theme.dart';
import '../vault/host_settings.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'key_editor.dart' show busyLabel;
import 'key_passphrase_dialog.dart';
import 'terminal_panel.dart' show connectProblemText;

typedef HostConnect = Future<SSHClient> Function(BuildContext context, HostPlace place);

typedef KeyCheck = Future<bool> Function(BuildContext context, HostPlace place);

HostEntry hostUsingKey(Vault vault, HostEntry host, KeyEntry key) => HostEntry.fromJson(host.id, {
  ...host.dataJson(),
  'username': vault.entry<IdentityEntry>(host.identityId)?.username ?? host.username,
  'auth': HostAuth.key.name,
  'key_id': key.id,
  'identity_id': null,
  if (signsInAsTheUser(vault, host)) 'own_sign_in': false,
});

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
      client = await widget.connect(context, widget.vault.at(host));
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
      final withKeyOnly = hostUsingKey(
        widget.vault,
        host,
        widget.keyEntry,
      ).copyWith(username: signsInAsTheUser(widget.vault, host) ? client.username : null, password: () => null);
      works = await widget.check(context, widget.vault.at(withKeyOnly));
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
    final maySwitch =
        widget.vault.takesChanges &&
        host != null &&
        !signsInAsTheUser(widget.vault, host) &&
        SignIn.of(widget.vault, host).keyId != widget.keyEntry.id;
    return AlertDialog(
      title: Text(t.installKey),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: done ? _result(t, host!, maySwitch: maySwitch) : _choice(t),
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
              if (_stage == _Stage.works && maySwitch)
                FilledButton(
                  key: const ValueKey('useInstalledKey'),
                  onPressed: () async {
                    if (_host case final latest?) {
                      await widget.vault.put(hostUsingKey(widget.vault, latest, widget.keyEntry));
                    }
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
        decoration: InputDecoration(labelText: t.installKeyOn, contentPadding: context.shape.choicePadding),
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

  List<Widget> _result(AppLocalizations t, HostEntry host, {required bool maySwitch}) {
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
      if (works && maySwitch) ...[
        const SizedBox(height: 12),
        Text(t.useKeyForHostHelp, style: TextStyle(color: c.muted, height: 1.4)),
      ],
    ];
  }
}
