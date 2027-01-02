import 'package:flutter/material.dart';
import 'package:tildeck_api/api.dart' as api;

import '../l10n/app_localizations.dart';
import '../theme.dart';
import 'account_page.dart';
import 'asks_before_closing.dart';
import 'form_section.dart';
import 'key_editor.dart' show busyLabel;
import 'page_or_dialog.dart';
import 'server_backups.dart';
import 'two_factor.dart';
import 'vault_screen.dart' show ErrorLine;

typedef _Kind = api.DestinationOptionsKindEnum;
typedef _Encryption = api.DestinationOptionsEncryptionEnum;

final _hostForm = RegExp(r'^[A-Za-z0-9._:%][A-Za-z0-9._:%-]*$');
final _urlForm = RegExp(r'^(https?://)?[^\s/?#@]+(/(?!/)[^\s?#]*)?$');

Future<bool> showBackupDestinationPage(BuildContext context, SyncServices services) async =>
    await showPageOrDialog<bool>(
      context,
      ({required asDialog}) => _DestinationPage(services: services, asDialog: asDialog),
    ) ??
    false;

class _DestinationPage extends StatefulWidget {
  const _DestinationPage({required this.services, required this.asDialog});

  final SyncServices services;
  final bool asDialog;

  @override
  State<_DestinationPage> createState() => _DestinationPageState();
}

class _DestinationPageState extends State<_DestinationPage> {
  final _form = GlobalKey<FormState>();
  final _address = TextEditingController();
  final _port = TextEditingController(text: '22');
  final _region = TextEditingController();
  final _bucket = TextEditingController();
  final _folder = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _privateKey = TextEditingController();
  final _passphrase = TextEditingController();
  final _keep = TextEditingController(text: '30');
  final _masterPassword = TextEditingController();

  var _kind = _Kind.s3;
  var _encryption = _Encryption.explicit;
  var _withKey = false;
  var _busy = false;
  String? _error;

  late final _all = [
    _address,
    _port,
    _region,
    _bucket,
    _folder,
    _username,
    _password,
    _privateKey,
    _passphrase,
    _keep,
    _masterPassword,
  ];

  bool get _hasHost => _kind == _Kind.sftp || _kind == _Kind.ftp;

  bool get _sendsPasswordInTheOpen => switch (_kind) {
    _Kind.ftp => _encryption == _Encryption.none,
    _Kind.s3 || _Kind.webdav => _address.text.trim().startsWith('http://'),
    _ => false,
  };

  @override
  void dispose() {
    for (final controller in _all) {
      controller.dispose();
    }
    super.dispose();
  }

  void _choose(_Kind kind) => setState(() {
    _kind = kind;
    _port.text = kind == _Kind.ftp ? '21' : '22';
    for (final controller in [_username, _password, _privateKey, _passphrase]) {
      controller.clear();
    }
    _error = null;
  });

  void _encrypt(_Encryption encryption) => setState(() {
    _encryption = encryption;
    _port.text = encryption == _Encryption.implicit ? '990' : '21';
  });

  api.DestinationOptions _options({String? hostKey}) {
    String? text(TextEditingController controller) => controller.text.trim().isEmpty ? null : controller.text.trim();
    String? secret(TextEditingController controller) => controller.text.isEmpty ? null : controller.text;
    String? url() => switch (text(_address)) {
      final address? when !address.contains('://') => 'https://$address',
      final address => address,
    };
    final folder = _folder.text.trim(), host = text(_address), port = int.tryParse(_port.text.trim());
    return switch (_kind) {
      _Kind.s3 => api.DestinationOptions(
        kind: _kind,
        endpoint: url(),
        region: text(_region),
        bucket: text(_bucket),
        folder: folder,
        accessKeyId: text(_username),
        secretAccessKey: secret(_password),
      ),
      _Kind.sftp => api.DestinationOptions(
        kind: _kind,
        host: host,
        port: port,
        folder: folder,
        username: text(_username),
        password: _withKey ? null : secret(_password),
        privateKey: _withKey ? secret(_privateKey) : null,
        passphrase: _withKey ? secret(_passphrase) : null,
        hostKey: hostKey,
      ),
      _Kind.ftp => api.DestinationOptions(
        kind: _kind,
        host: host,
        port: port,
        folder: folder,
        username: text(_username),
        password: secret(_password),
        encryption: _encryption,
      ),
      _ => api.DestinationOptions(
        kind: _kind,
        url: url(),
        folder: folder,
        username: text(_username),
        password: secret(_password),
      ),
    };
  }

  Future<void> _add() async {
    if (_busy || !_form.currentState!.validate()) return;
    final t = AppLocalizations.of(context);
    final accounts = widget.services.accounts;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      String? hostKey;
      if (_kind == _Kind.sftp) {
        final host = _address.text.trim(), port = int.parse(_port.text.trim());
        final shown = await accounts.backupHostKey(host, port);
        if (!mounted || !await _trusts(port == 22 ? host : '$host:$port', shown) || !mounted) return;
        hostKey = shown.hostKey;
      }
      await withSecondFactor(
        context,
        (code) => accounts.addBackupDestination(
          password: _masterPassword.text,
          options: _options(hostKey: hostKey),
          keep: int.parse(_keep.text.trim()),
          totpCode: code,
        ),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _error = backupErrorText(t, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _trusts(String host, api.HostKeyView shown) async =>
      await showDialog<bool>(
        context: context,
        builder: (_) => _TrustServer(host: host, shown: shown),
      ) ??
      false;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    String? required(String? v) => (v ?? '').trim().isEmpty ? t.fieldRequired : null;
    String? address(String? v) {
      final text = (v ?? '').trim();
      if (text.isEmpty) return _kind == _Kind.s3 ? null : t.fieldRequired;
      return (_hasHost ? _hostForm : _urlForm).hasMatch(text) ? null : t.backupAddressInvalid;
    }

    String? port(String? v) {
      final n = int.tryParse((v ?? '').trim());
      return n == null || n < 1 || n > 65535 ? t.portInvalid : null;
    }

    Widget field(
      String key,
      TextEditingController controller,
      String label, {
      bool secret = false,
      bool number = false,
      bool several = false,
      String? Function(String?)? validator,
      ValueChanged<String>? onChanged,
    }) => Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: TextFormField(
        key: ValueKey(key),
        controller: controller,
        enabled: !_busy,
        obscureText: secret,
        autocorrect: false,
        enableSuggestions: false,
        textDirection: TextDirection.ltr,
        keyboardType: number
            ? TextInputType.number
            : several
            ? TextInputType.multiline
            : null,
        minLines: several ? 3 : null,
        maxLines: several ? 6 : 1,
        validator: validator,
        onChanged: onChanged,
        decoration: InputDecoration(labelText: label),
      ),
    );

    final c = context.colors;
    return AsksBeforeClosing(
      typedIn: _all,
      hasTyped: () => [_address, _bucket, _username, _password, _privateKey].any((text) => text.text.isNotEmpty),
      child: Scaffold(
        appBar: pageOrDialogBar(context, t.backupAddDestination, asDialog: widget.asDialog),
        body: Form(
          key: _form,
          child: Column(
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(24),
                  children: [
                    SegmentedButton<_Kind>(
                      key: const ValueKey('destinationKind'),
                      showSelectedIcon: false,
                      segments: [
                        for (final (kind, name) in [
                          (_Kind.s3, 'S3'),
                          (_Kind.sftp, 'SFTP'),
                          (_Kind.ftp, 'FTP'),
                          (_Kind.webdav, 'WebDAV'),
                        ])
                          ButtonSegment(value: kind, enabled: !_busy, label: Text(name)),
                      ],
                      selected: {_kind},
                      onSelectionChanged: (chosen) => _choose(chosen.single),
                    ),
                    const SizedBox(height: 20),
                    if (_kind == _Kind.ftp)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 14),
                        child: DropdownButtonFormField<_Encryption>(
                          key: const ValueKey('destinationEncryption'),
                          initialValue: _encryption,
                          isExpanded: true,
                          decoration: InputDecoration(
                            labelText: t.backupEncryption,
                            contentPadding: context.shape.choicePadding,
                          ),
                          items: [
                            DropdownMenuItem(value: _Encryption.explicit, child: Text(t.backupEncryptionExplicit)),
                            DropdownMenuItem(value: _Encryption.implicit, child: Text(t.backupEncryptionImplicit)),
                            DropdownMenuItem(value: _Encryption.none, child: Text(t.backupEncryptionNone)),
                          ],
                          onChanged: _busy ? null : (chosen) => _encrypt(chosen!),
                        ),
                      ),
                    if (_hasHost)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: field('destinationAddress', _address, t.hostLabel, validator: address)),
                          const SizedBox(width: 12),
                          SizedBox(
                            width: 96,
                            child: field('destinationPort', _port, t.portLabel, number: true, validator: port),
                          ),
                        ],
                      )
                    else
                      field(
                        'destinationAddress',
                        _address,
                        t.addressLabel,
                        validator: address,
                        onChanged: (_) => setState(() {}),
                      ),
                    if (_kind == _Kind.s3) ...[
                      field('destinationRegion', _region, t.backupRegion),
                      field('destinationBucket', _bucket, t.backupBucket, validator: required),
                    ],
                    field('destinationFolder', _folder, t.folderLabel),
                    field(
                      'destinationUsername',
                      _username,
                      _kind == _Kind.s3 ? t.backupAccessKey : t.usernameLabel,
                      validator: _kind == _Kind.webdav ? null : required,
                    ),
                    if (_kind == _Kind.sftp) ...[
                      SegmentedButton<bool>(
                        key: const ValueKey('destinationWithKey'),
                        showSelectedIcon: false,
                        segments: [
                          ButtonSegment(value: false, enabled: !_busy, label: Text(t.passwordLabel)),
                          ButtonSegment(value: true, enabled: !_busy, label: Text(t.keyLabel)),
                        ],
                        selected: {_withKey},
                        onSelectionChanged: (chosen) => setState(() => _withKey = chosen.single),
                      ),
                      const SizedBox(height: 14),
                    ],
                    if (_kind == _Kind.sftp && _withKey) ...[
                      field('destinationKey', _privateKey, t.privateKeyLabel, several: true, validator: required),
                      field('destinationPassphrase', _passphrase, t.passphraseLabel, secret: true),
                    ] else
                      field(
                        'destinationPassword',
                        _password,
                        _kind == _Kind.s3 ? t.backupSecretKey : t.passwordLabel,
                        secret: true,
                        validator: _kind == _Kind.webdav ? null : required,
                      ),
                    if (_sendsPasswordInTheOpen)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 14),
                        child: Text(
                          t.backupPasswordInTheOpen,
                          key: const ValueKey('passwordInTheOpen'),
                          style: TextStyle(color: c.danger, height: 1.4),
                        ),
                      ),
                    field(
                      'destinationKeep',
                      _keep,
                      t.backupKeepLabel,
                      number: true,
                      validator: (text) => backupCountProblem(t, text ?? ''),
                    ),
                    Divider(color: c.line),
                    const SizedBox(height: 14),
                    field('ownerPassword', _masterPassword, t.masterPasswordLabel, secret: true, validator: required),
                    ErrorLine(_error, key: const ValueKey('destinationError')),
                  ],
                ),
              ),
              FormFooter(
                children: [
                  TextButton(onPressed: () => Navigator.maybePop(context), child: Text(t.cancel)),
                  FilledButton(
                    key: const ValueKey('saveDestination'),
                    onPressed: _busy ? null : _add,
                    child: busyLabel(_busy, t.addAction),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TrustServer extends StatelessWidget {
  const _TrustServer({required this.host, required this.shown});

  final String host;
  final api.HostKeyView shown;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return AlertDialog(
      icon: Icon(Icons.verified_user_outlined, color: c.brand, size: 32),
      title: Text(t.hostKeyNewTitle),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(t.hostKeyNewBody(host)),
            const SizedBox(height: 14),
            Text(t.hostKeyFingerprint, style: Theme.of(context).textTheme.labelMedium?.copyWith(color: c.muted)),
            const SizedBox(height: 4),
            SelectableText(
              '${shown.hostKey.split(' ').first}\n${shown.fingerprint}',
              key: const ValueKey('backupFingerprint'),
              textDirection: TextDirection.ltr,
              style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13, height: 1.5),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t.cancel)),
        FilledButton(
          key: const ValueKey('trustHostKey'),
          onPressed: () => Navigator.pop(context, true),
          child: Text(t.backupTrust),
        ),
      ],
    );
  }
}
