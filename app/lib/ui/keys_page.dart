import 'dart:convert';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../l10n/app_localizations.dart';
import '../ssh/certificates.dart';
import '../ssh/keys.dart';
import '../ssh/local_files.dart';
import '../ssh/private_keys.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'desktop_sidebar.dart' show isDesktopLayout;
import 'entry_users.dart';
import 'item_card.dart';
import 'key_details.dart';
import 'key_editor.dart';
import 'key_install_dialog.dart';
import 'key_passphrase_dialog.dart';
import 'known_hosts_page.dart';
import 'search_box.dart';

export 'key_editor.dart' show showKeyEditor, showKeyGenerator;
export 'key_install_dialog.dart' show HostConnect, KeyCheck;

class KeysPage extends StatefulWidget {
  const KeysPage({super.key, required this.vault, this.connect, this.check, this.files = const DeviceFiles()});

  final Vault vault;

  /// For installing a key on a saved host; null hides it.
  final HostConnect? connect;
  final KeyCheck? check;
  final LocalFiles files;

  @override
  State<KeysPage> createState() => _KeysPageState();
}

class _KeysPageState extends State<KeysPage> {
  Vault get vault => widget.vault;

  static final _dropSupported = Platform.isWindows || Platform.isLinux || Platform.isMacOS;
  var _dragOver = false;
  var _query = '';

  /// Keys saved before their public half was kept: read once, here.
  final _read = <String, KeyInfo?>{};

  KeyInfo? _info(KeyEntry key) {
    if (key.publicKey != null) {
      return KeyInfo.ofPublicKey(key.publicKey!);
    }
    return _read.putIfAbsent(key.id, () => readKey(key.privateKey, passphrase: key.passphrase, comment: key.name));
  }

  void _message(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _add() async {
    final t = AppLocalizations.of(context);
    // A sheet from the bottom on a phone; a small dialog on the desktop.
    Widget choices(BuildContext context) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            key: const ValueKey('generateKey'),
            leading: const Icon(Icons.auto_awesome_outlined),
            title: Text(t.generateKey),
            onTap: () => Navigator.pop(context, 'generate'),
          ),
          ListTile(
            key: const ValueKey('importKey'),
            leading: const Icon(Icons.file_download_outlined),
            title: Text(t.importKey),
            onTap: () => Navigator.pop(context, 'import'),
          ),
        ],
      ),
    );
    final choice = isDesktopLayout(context)
        ? await showDialog<String>(
            context: context,
            builder: (context) => Dialog(child: SizedBox(width: 380, child: choices(context))),
          )
        : await showModalBottomSheet<String>(context: context, builder: choices);
    if (!mounted || choice == null) return;
    if (choice == 'generate') {
      await showKeyGenerator(context, vault);
    } else {
      await showKeyEditor(context, vault, files: widget.files);
    }
  }

  Future<void> _dropped(List<String> paths) async {
    setState(() => _dragOver = false);
    for (final path in paths) {
      final file = File(path);
      final name = path.split(RegExp(r'[\\/]')).last;
      final size = await FileSystemEntity.isFile(path) ? await file.length() : 0;
      final read = await readKeyFile(PickedFile(name, size, file.openRead));
      if (!mounted) return;
      await showKeyEditor(context, vault, files: widget.files, file: read);
    }
  }

  Future<void> _export(KeyEntry key) async {
    final t = AppLocalizations.of(context);
    final current = await keyPassphraseFor(context, vault, key);
    if (current == null || !mounted) return;
    final passphrase = await showDialog<String>(context: context, builder: (_) => const _ExportKey());
    if (passphrase == null || !mounted) return;
    try {
      final pem = await exportKey(key.privateKey, passphrase: current, newPassphrase: passphrase);
      final name = _fileName(key);
      final file = await widget.files.downloadTarget(name);
      await file.writeAsString('${pem.trim()}\n');
      final kept = await widget.files.keep(file, name);
      if (kept != null && mounted) _message(t.keyExported(kept));
    } on PrivateKeyException catch (e) {
      if (mounted) _message(privateKeyProblemText(t, e.problem));
    } on FileSystemException catch (e) {
      if (mounted) _message(t.keyExportFailed(e.osError?.message ?? e.message));
    }
  }

  /// Like ssh-keygen's: id_ed25519, id_rsa, and the key's name after it.
  static String _fileName(KeyEntry key) {
    final kind = switch (key.keyType) {
      'ssh-ed25519' => 'ed25519',
      'ssh-rsa' => 'rsa',
      final other => other?.replaceAll(RegExp('[^a-z0-9]'), '') ?? 'key',
    };
    final name = key.name.toLowerCase().replaceAll(RegExp('[^a-z0-9]+'), '_').replaceAll(RegExp(r'^_|_$'), '');
    return name.isEmpty ? 'id_$kind' : 'id_${kind}_$name';
  }

  /// [details] and, under them, what the key's certificate allows.
  Widget _withCertificate(BuildContext context, KeyEntry key, Widget details) {
    final certificate = key.certificate == null ? null : readCertificate(key.certificate!);
    if (certificate == null) return details;
    final t = AppLocalizations.of(context);
    final c = context.colors;
    // With the year: an expiry date without one is ambiguous.
    final date = DateFormat.yMMMd(Localizations.localeOf(context).toLanguageTag()).format;
    // Usernames keep their own order inside a Hebrew sentence.
    final principals = certificate.principals.isEmpty
        ? t.certificateAnyUser
        : '\u2066${certificate.principals.join(', ')}\u2069';
    final expired = certificate.expiredAt(DateTime.now());
    final text = expired
        ? t.certificateExpired(date(certificate.validBefore!.toLocal()))
        : certificate.validBefore == null
        ? t.certificateForever(principals)
        : t.certificateValid(principals, date(certificate.validBefore!.toLocal()));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        details,
        const SizedBox(height: 2),
        Text(
          text,
          key: ValueKey('certificate-${key.name}'),
          style: TextStyle(fontSize: 12, color: expired ? c.danger : c.success),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    // On the desktop: a button in the header, not one floating over the
    // list, and the sidebar has the known hosts.
    final desktop = isDesktopLayout(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(t.keysTitle),
        actions: [
          if (desktop)
            FilledButton.icon(
              key: const ValueKey('addKey'),
              icon: const Icon(Icons.add, size: 18),
              label: Text(t.addKey),
              onPressed: _add,
            )
          else
            TextButton.icon(
              key: const ValueKey('openKnownHosts'),
              icon: const Icon(Icons.verified_user_outlined, size: 18),
              label: Text(t.knownHostsTitle),
              onPressed: () =>
                  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => KnownHostsPage(vault: vault))),
            ),
          const SizedBox(width: 8),
        ],
      ),
      floatingActionButton: desktop
          ? null
          : FloatingActionButton.extended(
              key: const ValueKey('addKey'),
              icon: const Icon(Icons.add),
              label: Text(t.addKey),
              onPressed: _add,
            ),
      body: _dropTarget(
        t,
        ListenableBuilder(
          listenable: vault,
          builder: (context, _) {
            final keys = vault.keys;
            final shown = [
              for (final key in keys)
                if (matchesWords(_query, [key.name, key.keyType ?? '', key.fingerprint ?? '', key.publicKey ?? '']))
                  key,
            ];
            if (keys.isEmpty) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Text(
                    _dropSupported ? t.noKeysYetDrop : t.noKeysYet,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: c.muted, height: 1.5),
                  ),
                ),
              );
            }
            return ListView(
              padding: listPadding(context, bottom: 96),
              children: [
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: desktop ? 340 : double.infinity),
                    child: SearchBox(
                      fieldKey: const ValueKey('searchKeys'),
                      hint: t.searchKeys,
                      onChanged: (v) => setState(() => _query = v),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                if (shown.isEmpty) Text(t.noMatches, style: TextStyle(color: c.muted)),
                ItemGrid(
                  minWidth: 420,
                  children: [
                    for (final key in shown)
                      Builder(
                        builder: (context) {
                          final info = _info(key);
                          return ItemCard(
                            key: ValueKey('key-${key.name}'),
                            tapKey: ValueKey('openKey-${key.name}'),
                            onTap: () => showKeyDetails(context, vault, key.id),
                            icon: Icons.key_rounded,
                            iconColor: info == null ? c.danger : null,
                            title: key.name,
                            subtitle: info == null
                                ? Text(t.keyUnreadable, style: TextStyle(color: c.danger))
                                : _withCertificate(
                                    context,
                                    key,
                                    Text(
                                      // The whole fingerprint: it is what is compared.
                                      '${info.type}\n${info.fingerprint}',
                                      textDirection: TextDirection.ltr,
                                      textAlign: Directionality.of(context) == TextDirection.rtl
                                          ? TextAlign.right
                                          : TextAlign.left,
                                      style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5, height: 1.4),
                                    ),
                                  ),
                            trailing: PopupMenuButton<String>(
                              key: ValueKey('keyMenu-${key.name}'),
                              iconSize: 18,
                              iconColor: c.muted,
                              onSelected: (action) async {
                                switch (action) {
                                  case 'details':
                                    await showKeyDetails(context, vault, key.id);
                                  case 'copy':
                                    await Clipboard.setData(ClipboardData(text: info!.publicKey));
                                    _message(t.publicKeyCopied);
                                  case 'install':
                                    await showInstallKey(
                                      context,
                                      vault,
                                      key,
                                      info!.publicKey,
                                      connect: widget.connect!,
                                      check: widget.check!,
                                    );
                                  case 'export':
                                    await _export(key);
                                  case 'certificate':
                                    await showDialog<void>(
                                      context: context,
                                      builder: (_) => _AddCertificate(vault: vault, keyEntry: key, files: widget.files),
                                    );
                                  case 'removeCertificate':
                                    await vault.put(key.withCertificate(null));
                                  case 'delete':
                                    await deleteUsedEntry(
                                      context,
                                      vault,
                                      key,
                                      name: key.name,
                                      users: EntryUsers.ofKey(vault, key.id),
                                      consequence: t.deleteUsedKey,
                                    );
                                }
                              },
                              itemBuilder: (_) => [
                                PopupMenuItem(
                                  key: const ValueKey('keyDetails'),
                                  value: 'details',
                                  child: Text(t.keyDetailsTitle),
                                ),
                                if (info != null) ...[
                                  PopupMenuItem(
                                    key: const ValueKey('copyPublicKey'),
                                    value: 'copy',
                                    child: Text(t.copyPublicKey),
                                  ),
                                  if (widget.connect != null && widget.check != null)
                                    PopupMenuItem(
                                      key: const ValueKey('installKey'),
                                      value: 'install',
                                      child: Text(t.installKey),
                                    ),
                                  PopupMenuItem(
                                    key: const ValueKey('exportKey'),
                                    value: 'export',
                                    child: Text(t.exportKey),
                                  ),
                                  if (key.certificate == null)
                                    PopupMenuItem(
                                      key: const ValueKey('addCertificate'),
                                      value: 'certificate',
                                      child: Text(t.addCertificate),
                                    )
                                  else
                                    PopupMenuItem(
                                      key: const ValueKey('removeCertificate'),
                                      value: 'removeCertificate',
                                      child: Text(t.removeCertificate),
                                    ),
                                ],
                                PopupMenuItem(
                                  key: const ValueKey('deleteKey'),
                                  value: 'delete',
                                  child: Text(t.deleteAction),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _dropTarget(AppLocalizations t, Widget page) {
    if (!_dropSupported) return page;
    final c = context.colors;
    return DropTarget(
      onDragEntered: (_) => setState(() => _dragOver = true),
      onDragExited: (_) => setState(() => _dragOver = false),
      onDragDone: (detail) => _dropped([for (final f in detail.files) f.path]),
      child: Stack(
        children: [
          Positioned.fill(child: page),
          if (_dragOver)
            Positioned.fill(
              child: IgnorePointer(
                child: ColoredBox(
                  color: c.brand.withValues(alpha: 0.18),
                  child: Center(
                    child: Text(
                      t.dropToImportKey,
                      style: TextStyle(color: c.brand, fontSize: 20, fontWeight: FontWeight.w800),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Asks for a passphrase for an exported key file. Returns it (empty for
/// none), or null when cancelled.
class _ExportKey extends StatefulWidget {
  const _ExportKey();

  @override
  State<_ExportKey> createState() => _ExportKeyState();
}

class _ExportKeyState extends State<_ExportKey> {
  final _passphrase = TextEditingController();

  @override
  void dispose() {
    _passphrase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return AlertDialog(
      title: Text(t.exportKey),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(t.exportKeyHelp, style: TextStyle(color: c.muted, height: 1.4)),
            const SizedBox(height: 14),
            TextField(
              key: const ValueKey('exportPassphrase'),
              controller: _passphrase,
              obscureText: true,
              autofocus: true,
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(labelText: t.exportPassphrase),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(
          key: const ValueKey('saveExport'),
          onPressed: () => Navigator.pop(context, _passphrase.text),
          child: Text(t.save),
        ),
      ],
    );
  }
}

/// Adds an OpenSSH certificate to a key, pasted or from its -cert.pub file.
class _AddCertificate extends StatefulWidget {
  const _AddCertificate({required this.vault, required this.keyEntry, required this.files});

  final Vault vault;
  final KeyEntry keyEntry;
  final LocalFiles files;

  @override
  State<_AddCertificate> createState() => _AddCertificateState();
}

class _AddCertificateState extends State<_AddCertificate> {
  final _text = TextEditingController();
  String? _problem;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _fromFile() async {
    final picked = await widget.files.pickToUpload();
    if (picked.isEmpty) return;
    final text = await utf8.decoder.bind(picked.first.read()).join();
    setState(() {
      _text.text = text.trim();
      _problem = null;
    });
  }

  Future<void> _save() async {
    final t = AppLocalizations.of(context);
    final key = widget.keyEntry;
    final certificate = readCertificate(_text.text);
    if (certificate == null) {
      setState(() => _problem = t.certificateUnreadable);
      return;
    }
    if (!certificateMatches(certificate, key.publicKey ?? readKey(key.privateKey)?.publicKey ?? '')) {
      setState(() => _problem = t.certificateOtherKey);
      return;
    }
    await widget.vault.put(key.withCertificate(_text.text.trim()));
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return AlertDialog(
      title: Text(t.addCertificate),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(t.certificateHelp, style: TextStyle(color: c.muted, height: 1.4)),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('certificateText'),
              controller: _text,
              minLines: 3,
              maxLines: 6,
              textDirection: TextDirection.ltr,
              autocorrect: false,
              enableSuggestions: false,
              style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12),
              onChanged: (_) => setState(() => _problem = null),
              decoration: InputDecoration(labelText: t.certificateLabel, alignLabelWithHint: true),
            ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                key: const ValueKey('certificateFromFile'),
                icon: const Icon(Icons.folder_open_outlined),
                label: Text(t.keyFromFile),
                onPressed: _fromFile,
              ),
            ),
            if (_problem != null)
              Text(
                _problem!,
                key: const ValueKey('certificateProblem'),
                style: TextStyle(color: c.danger),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(key: const ValueKey('saveCertificate'), onPressed: _save, child: Text(t.save)),
      ],
    );
  }
}
