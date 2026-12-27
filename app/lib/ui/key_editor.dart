import 'dart:async';
import 'dart:convert';
import 'dart:io' show FileSystemException;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';
import '../ssh/keys.dart';
import '../ssh/local_files.dart';
import '../ssh/ppk.dart' show looksLikePpk;
import '../ssh/private_keys.dart';
import '../theme.dart';
import '../vault/key_passphrases.dart';
import '../vault/models.dart';
import '../vault/new_key.dart';
import '../vault/take_back.dart';
import '../vault/usage.dart';
import '../vault/vault.dart';
import 'asks_before_closing.dart';
import 'entry_users.dart';
import 'form_section.dart';
import 'vault_switcher.dart';

export '../vault/new_key.dart' show newKeyEntry;

typedef KeyFile = ({String name, String? text});

class KeyChangedElsewhere implements Exception {
  const KeyChangedElsewhere();
}

class KeyStaysWithItsOwner implements Exception {
  const KeyStaysWithItsOwner();
}

const _largestKeyFile = 256 * 1024;

Future<KeyFile> readKeyFile(PickedFile file) async {
  if ((file.size ?? 0) > _largestKeyFile) return (name: file.name, text: null);
  try {
    return (name: file.name, text: (await utf8.decoder.bind(file.read()).join()).trim());
  } catch (_) {
    return (name: file.name, text: null);
  }
}

Future<KeyEntry> addKey(
  Vault vault, {
  required String name,
  required FutureOr<String> pem,
  String passphrase = '',
  bool savePassphrase = true,
  KeyEntry? replacing,
}) async {
  final passphrases = KeyPassphrases.of(vault);
  final entry = await newKeyEntry(
    vault,
    name: name,
    pem: await pem,
    passphrase: passphrase,
    savePassphrase: savePassphrase,
    id: replacing?.id,
  );
  if (vault is SharedVault && !SharedVault.canHold(entry)) throw const KeyStaysWithItsOwner();
  if (replacing == null) {
    await changeForNow(vault, entries: [entry]);
  } else {
    final change = entry.dataJson()..removeWhere((field, value) => field == 'name' && value == replacing.name);
    if (!await changeUnlessReplaced(vault, replacing, change)) throw const KeyChangedElsewhere();
  }
  final kept = entry.privateKey!;
  if (!savePassphrase && privateKeyIsProtected(kept)) {
    passphrases.remember(kept, passphrase);
  }
  return entry;
}

String privateKeyProblemText(AppLocalizations t, PrivateKeyProblem problem, {bool putty = false}) => switch (problem) {
  PrivateKeyProblem.notAKey => t.keyNotAKey,
  PrivateKeyProblem.publicKey => t.keyIsPublic,
  PrivateKeyProblem.passphraseNeeded => putty ? t.ppkPassphraseNeeded : t.keyPassphraseNeeded,
  PrivateKeyProblem.wrongPassphrase => putty ? t.ppkWrongPassphrase : t.keyPassphraseWrong,
  PrivateKeyProblem.unsupported => putty ? t.ppkUnsupported : t.keyUnsupported,
};

Widget busyLabel(bool busy, String label) =>
    busy ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)) : Text(label);

Future<String?> showKeyEditor(
  BuildContext context,
  Vault vault, {
  LocalFiles files = const DeviceFiles(),
  KeyFile? file,
  KeyEntry? replacing,
  bool choosesVault = false,
}) => showDialog<String>(
  context: context,
  builder: (_) => _ImportKey(vault: vault, files: files, file: file, replacing: replacing, choosesVault: choosesVault),
);

Widget dialogProblem(BuildContext context, String problem) => Padding(
  key: const ValueKey('dialogProblem'),
  padding: const EdgeInsets.only(top: 10),
  child: Text(problem, style: TextStyle(color: context.colors.danger)),
);

Future<String?> showKeyGenerator(BuildContext context, Vault vault, {bool choosesVault = false}) => showDialog<String>(
  context: context,
  builder: (_) => _GenerateKey(vault: vault, choosesVault: choosesVault),
);

class _GenerateKey extends StatefulWidget {
  const _GenerateKey({required this.vault, required this.choosesVault});

  final Vault vault;
  final bool choosesVault;

  @override
  State<_GenerateKey> createState() => _GenerateKeyState();
}

class _GenerateKeyState extends State<_GenerateKey> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _passphrase = TextEditingController();
  final _repeat = TextEditingController();
  late final _typedIn = [_name, _passphrase, _repeat];
  late var _vault = widget.vault;
  var _kind = KeyKind.ed25519;
  var _save = true;
  var _working = false;
  var _notSaved = false;

  @override
  void dispose() {
    for (final c in _typedIn) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _generate() async {
    if (!_form.currentState!.validate()) return;
    setState(() {
      _working = true;
      _notSaved = false;
    });
    final name = _name.text.trim();
    final passphrase = _passphrase.text;
    try {
      final entry = await addKey(
        _vault,
        name: name,
        pem: generateKey(_kind, _vault.crypto.sodium, name, passphrase: passphrase),
        passphrase: passphrase,
        savePassphrase: _save,
      );
      if (mounted) Navigator.pop(context, entry.id);
    } on FileSystemException {
      if (mounted) setState(() => _notSaved = true);
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final sizes = KeyKind.values.where((k) => k.family == _kind.family).toList();
    return AsksBeforeClosing(
      typedIn: _typedIn,
      hasTyped: () => !_working && _typedIn.any((text) => text.text.isNotEmpty),
      child: AlertDialog(
        title: Text(t.generateKey),
        content: SizedBox(
          width: 440,
          child: Form(
            key: _form,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 6),
                  VaultField(
                    vault: _vault,
                    onChanged: widget.choosesVault && !_working ? (chosen) => setState(() => _vault = chosen) : null,
                  ),
                  TextFormField(
                    key: const ValueKey('keyName'),
                    controller: _name,
                    autofocus: true,
                    validator: (v) => (v ?? '').trim().isEmpty ? t.fieldRequired : null,
                    decoration: InputDecoration(labelText: t.keyNameLabel, hintText: t.keyNameHint),
                  ),
                  const SizedBox(height: 14),
                  SegmentedButton<KeyFamily>(
                    key: const ValueKey('keyKind'),
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: KeyFamily.ed25519, label: Text('Ed25519')),
                      ButtonSegment(value: KeyFamily.ecdsa, label: Text('ECDSA')),
                      ButtonSegment(value: KeyFamily.rsa, label: Text('RSA')),
                    ],
                    selected: {_kind.family},
                    onSelectionChanged: _working
                        ? null
                        : (s) => setState(
                            () => _kind = switch (s.first) {
                              KeyFamily.ed25519 => KeyKind.ed25519,
                              KeyFamily.ecdsa => KeyKind.ecdsa256,
                              KeyFamily.rsa => KeyKind.rsa4096,
                            },
                          ),
                  ),
                  const SizedBox(height: 8),
                  Text(switch (_kind.family) {
                    KeyFamily.ed25519 => t.keyEd25519Help,
                    KeyFamily.ecdsa => t.keyEcdsaHelp,
                    KeyFamily.rsa => t.keyRsaHelp,
                  }, style: TextStyle(color: c.muted, fontSize: 12.5, height: 1.4)),
                  if (sizes.length > 1) ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final kind in sizes)
                          ChoiceChip(
                            key: ValueKey('keySize-${kind.bits}'),
                            label: Text(kind.family == KeyFamily.ecdsa ? 'P-${kind.bits}' : '${kind.bits}'),
                            selected: kind == _kind,
                            onSelected: _working ? null : (_) => setState(() => _kind = kind),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 14),
                  TextFormField(
                    key: const ValueKey('newKeyPassphrase'),
                    controller: _passphrase,
                    obscureText: true,
                    textDirection: TextDirection.ltr,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(labelText: t.newKeyPassphrase),
                  ),
                  if (_passphrase.text.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    TextFormField(
                      key: const ValueKey('repeatKeyPassphrase'),
                      controller: _repeat,
                      obscureText: true,
                      textDirection: TextDirection.ltr,
                      validator: (v) => v == _passphrase.text ? null : t.passphrasesDiffer,
                      decoration: InputDecoration(labelText: t.repeatPassphrase),
                    ),
                    _SavePassphrase(value: _save, onChanged: (v) => setState(() => _save = v)),
                  ],
                  if (_notSaved) dialogProblem(context, t.vaultNotCreated),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: _working ? null : () => Navigator.maybePop(context), child: Text(t.cancel)),
          FilledButton(
            key: const ValueKey('generate'),
            onPressed: _working ? null : _generate,
            child: busyLabel(_working, t.generateButton),
          ),
        ],
      ),
    );
  }
}

class _SavePassphrase extends StatelessWidget {
  const _SavePassphrase({required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return SwitchListTile(
      key: const ValueKey('savePassphrase'),
      contentPadding: EdgeInsets.zero,
      title: Text(t.savePassphrase),
      subtitle: Text(t.savePassphraseHelp, style: TextStyle(color: context.colors.muted, fontSize: 12.5)),
      value: value,
      onChanged: onChanged,
    );
  }
}

class _ImportKey extends StatefulWidget {
  const _ImportKey({required this.vault, required this.files, this.file, this.replacing, required this.choosesVault});

  final Vault vault;
  final LocalFiles files;
  final KeyFile? file;
  final KeyEntry? replacing;
  final bool choosesVault;

  @override
  State<_ImportKey> createState() => _ImportKeyState();
}

class _ImportKeyState extends State<_ImportKey> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.replacing?.name);
  final _pem = TextEditingController();
  final _passphrase = TextEditingController();
  late final _typedIn = [_name, _pem, _passphrase];
  late var _vault = widget.vault;
  var _savePassphrase = true;
  var _protected = false;
  var _working = false;
  String? _problem;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final file = widget.file;
    if (file != null && _pem.text.isEmpty && _problem == null) _take(file);
  }

  @override
  void dispose() {
    for (final c in _typedIn) {
      c.dispose();
    }
    super.dispose();
  }

  void _take(KeyFile file) {
    final t = AppLocalizations.of(context);
    final text = file.text;
    if (text == null) {
      _problem = t.keyFileUnreadable(file.name);
      return;
    }
    _pem.text = text;
    if (_name.text.trim().isEmpty) _name.text = file.name;
    _look();
  }

  void _look() {
    _problem = null;
    _protected = false;
    if (_pem.text.trim().isEmpty) return;
    try {
      openPrivateKey(_pem.text);
    } on PrivateKeyException catch (e) {
      _protected = e.problem == PrivateKeyProblem.passphraseNeeded;
      if (!_protected && e.problem != PrivateKeyProblem.notAKey) {
        _problem = privateKeyProblemText(AppLocalizations.of(context), e.problem, putty: looksLikePpk(_pem.text));
      }
    }
  }

  Future<void> _fromFile() async {
    final picked = await widget.files.pickToUpload();
    if (picked.isEmpty) return;
    final file = await readKeyFile(picked.first);
    if (mounted) setState(() => _take(file));
  }

  Future<void> _paste() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim() ?? '';
    if (!mounted) return;
    setState(() {
      if (text.isEmpty) {
        _problem = AppLocalizations.of(context).clipboardEmpty;
      } else {
        _pem.text = text;
        _look();
      }
    });
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    final t = AppLocalizations.of(context);
    setState(() {
      _working = true;
      _problem = null;
    });
    try {
      final entry = await addKey(
        _vault,
        name: _name.text.trim(),
        pem: _pem.text,
        passphrase: _protected ? _passphrase.text : '',
        savePassphrase: _savePassphrase,
        replacing: widget.replacing,
      );
      if (mounted) Navigator.pop(context, entry.id);
    } on PrivateKeyException catch (e) {
      if (mounted) {
        setState(() => _problem = privateKeyProblemText(t, e.problem, putty: looksLikePpk(_pem.text)));
      }
    } on KeyChangedElsewhere {
      if (mounted) setState(() => _problem = t.keyChangedElsewhere);
    } on KeyStaysWithItsOwner {
      if (mounted) setState(() => _problem = t.sharedKeySecurityKey);
    } on FileSystemException {
      if (mounted) setState(() => _problem = t.vaultNotCreated);
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    String? required(String? v) => (v ?? '').trim().isEmpty ? t.fieldRequired : null;
    return AsksBeforeClosing(
      typedIn: _typedIn,
      hasTyped: () =>
          !_working &&
          (_typedIn.skip(1).any((text) => text.text.isNotEmpty) || _name.text != (widget.replacing?.name ?? '')),
      child: AlertDialog(
        title: Text(widget.replacing == null ? t.importKey : t.replaceKey),
        content: SizedBox(
          width: 480,
          child: Form(
            key: _form,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.replacing case final replaced?) ...[
                    Text(t.replaceKeyHelp, style: TextStyle(color: c.muted, height: 1.4)),
                    if (EntryUsers.of(_vault, {replaced.id}) case final users when !users.isEmpty) ...[
                      FormSectionTitle(t.usedByTitle),
                      EntryUsersList(key: const ValueKey('usedBy'), users: users),
                    ],
                    const SizedBox(height: 8),
                  ],
                  const SizedBox(height: 6),
                  VaultField(
                    vault: _vault,
                    onChanged: widget.choosesVault && !_working
                        ? (chosen) => setState(() {
                            _vault = chosen;
                            _look();
                          })
                        : null,
                  ),
                  TextFormField(
                    key: const ValueKey('keyName'),
                    controller: _name,
                    validator: required,
                    decoration: InputDecoration(labelText: t.keyNameLabel, hintText: t.keyNameHint),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    key: const ValueKey('keyPem'),
                    controller: _pem,
                    textDirection: TextDirection.ltr,
                    style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12),
                    minLines: 4,
                    maxLines: 8,
                    autocorrect: false,
                    enableSuggestions: false,
                    validator: required,
                    onChanged: (_) => setState(_look),
                    decoration: InputDecoration(
                      labelText: t.privateKeyLabel,
                      hintText: t.privateKeyHint,
                      alignLabelWithHint: true,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 4,
                    children: [
                      TextButton.icon(
                        key: const ValueKey('keyFromClipboard'),
                        icon: const Icon(Icons.content_paste_rounded),
                        label: Text(t.keyFromClipboard),
                        onPressed: _paste,
                      ),
                      TextButton.icon(
                        key: const ValueKey('keyFromFile'),
                        icon: const Icon(Icons.folder_open_outlined),
                        label: Text(t.keyFromFile),
                        onPressed: _fromFile,
                      ),
                    ],
                  ),
                  if (_protected) ...[
                    const SizedBox(height: 8),
                    TextFormField(
                      key: const ValueKey('keyPassphrase'),
                      controller: _passphrase,
                      obscureText: true,
                      textDirection: TextDirection.ltr,
                      onChanged: (_) => setState(() => _problem = null),
                      onFieldSubmitted: (_) => _save(),
                      decoration: InputDecoration(labelText: t.keyPassphraseLabel),
                    ),
                    _SavePassphrase(value: _savePassphrase, onChanged: (v) => setState(() => _savePassphrase = v)),
                  ],
                  if (_problem case final problem?) dialogProblem(context, problem),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: _working ? null : () => Navigator.maybePop(context), child: Text(t.cancel)),
          FilledButton(
            key: const ValueKey('saveKey'),
            onPressed: _working ? null : _save,
            child: Text(widget.replacing == null ? t.save : t.replaceKeyButton),
          ),
        ],
      ),
    );
  }
}
