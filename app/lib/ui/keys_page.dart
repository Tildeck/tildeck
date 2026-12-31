import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../l10n/app_localizations.dart';
import '../ssh/certificates.dart';
import '../ssh/keys.dart';
import '../ssh/local_files.dart';
import '../ssh/private_keys.dart';
import '../theme.dart';
import '../vault/device_keys.dart';
import '../vault/key_passphrases.dart';
import '../vault/models.dart';
import '../vault/shown_vaults.dart';
import '../vault/vault.dart';
import 'action_menu.dart';
import 'copy_to_vault.dart';
import 'desktop_sidebar.dart' show isDesktopLayout;
import 'device_key.dart';
import 'entry_users.dart';
import 'file_drop.dart';
import 'item_card.dart';
import 'item_selection.dart';
import 'key_details.dart';
import 'key_editor.dart';
import 'key_install_dialog.dart';
import 'key_passphrase_dialog.dart';
import 'security_key_creator.dart';
import 'security_key_dialog.dart';
import 'search_box.dart';
import 'vault_switcher.dart';

export 'key_editor.dart' show showKeyEditor, showKeyGenerator;
export 'key_install_dialog.dart' show HostConnect, KeyCheck;

typedef KeyPlace = EntryPlace<KeyEntry>;

class KeysPage extends StatefulWidget {
  const KeysPage({super.key, required this.vault, this.connect, this.check, this.files = const DeviceFiles()});

  final PersonalVault vault;

  final HostConnect? connect;
  final KeyCheck? check;
  final LocalFiles files;

  @override
  State<KeysPage> createState() => _KeysPageState();
}

class _KeysPageState extends State<KeysPage> with ItemSelection {
  PersonalVault get _vault => widget.vault;
  ShownVaults get _shownVaults => ShownVaults.of(_vault);

  var _query = '';

  final _readWithoutPublicKey = <String, KeyInfo?>{};

  KeyInfo? _info(KeyPlace place) {
    final key = place.entry;
    if (key.publicKey != null) {
      return KeyInfo.ofPublicKey(key.publicKey!);
    }
    return _readWithoutPublicKey.putIfAbsent(
      _idOf(place),
      () => readKey(key.privateKey!, passphrase: key.passphrase, comment: key.name),
    );
  }

  static String _idOf(KeyPlace place) => place.vault.refTo(place.entry.id);

  List<KeyPlace> get _keys => [
    for (final vault in _shownVaults.all)
      for (final key in vault.keys) (vault: vault, entry: key),
  ];

  List<KeyPlace> get _shown => [
    for (final place in _keys)
      if (place.entry case final key
          when matchesWords(_query, [key.name, key.keyType ?? '', key.fingerprint ?? '', key.publicKey ?? '']))
        place,
  ];

  List<KeyPlace> get _selectedKeys => [
    for (final place in _keys)
      if (selected.contains(_idOf(place))) place,
  ];

  @override
  List<String> get shownIds => [
    for (final place in _shown)
      if (place.vault.takesChanges) _idOf(place),
  ];

  Future<void> _delete(List<KeyPlace> keys) async {
    final deleted = await deleteEntries(
      context,
      keys,
      nameOf: (key) => key.name,
      consequence: AppLocalizations.of(context).deleteUsedKey,
    );
    if (deleted && mounted) clearSelection();
  }

  @override
  void deleteSelected() => _delete(_selectedKeys);

  void _message(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _add(Vault vault) async {
    final t = AppLocalizations.of(context);
    final holdsHardwareKeys = vault is PersonalVault;
    final securityKeys = holdsHardwareKeys ? SecurityKeysScope.of(context) : null;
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
          if (holdsHardwareKeys && DeviceKeys.of(vault).supported)
            ListTile(
              key: const ValueKey('createDeviceKeyChoice'),
              leading: const Icon(Icons.phonelink_lock_outlined),
              title: Text(t.deviceKeyCreate),
              onTap: () => Navigator.pop(context, 'device'),
            ),
          if (securityKeys != null)
            ListTile(
              key: const ValueKey('createOnSecurityKeyChoice'),
              leading: const Icon(Icons.usb),
              title: Text(t.createOnSecurityKey),
              onTap: () => Navigator.pop(context, 'securityKey'),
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
    switch (choice) {
      case 'generate':
        await showKeyGenerator(context, vault, choosesVault: true);
      case 'device':
        await showDeviceKeyCreator(context, vault);
      case 'securityKey':
        await showSecurityKeyCreator(context, vault, securityKeys!);
      default:
        await showKeyEditor(context, vault, files: widget.files, choosesVault: true);
    }
  }

  Future<void> _replace(KeyPlace place) async {
    final (:vault, entry: key) = place;
    final said = AppLocalizations.of(context).keyReplaced(key.name);
    if (await showKeyEditor(context, vault, files: widget.files, replacing: key) != null && mounted) _message(said);
  }

  Future<void> _dropped(List<String> paths) async {
    final vault = _shownVaults.forNewEntries;
    if (vault == null) return;
    for (final path in paths) {
      final read = await readKeyFile(await droppedFile(path));
      if (!mounted) return;
      await showKeyEditor(context, vault, files: widget.files, file: read, choosesVault: true);
    }
  }

  Future<void> _export(KeyPlace place) async {
    final (:vault, entry: key) = place;
    final t = AppLocalizations.of(context);
    final current = await keyPassphraseFor(context, vault, key);
    if (current == null || !mounted) return;
    final passphrase = await showDialog<String>(context: context, builder: (_) => const _ExportKey());
    if (passphrase == null || !mounted) return;
    try {
      final pem = await exportKey(key.privateKey!, passphrase: current, newPassphrase: passphrase);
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

  static String _fileName(KeyEntry key) {
    final kind = switch (key.keyType) {
      'ssh-ed25519' => 'ed25519',
      'ssh-rsa' => 'rsa',
      'sk-ssh-ed25519@openssh.com' => 'ed25519_sk',
      'sk-ecdsa-sha2-nistp256@openssh.com' => 'ecdsa_sk',
      final other => other?.replaceAll(RegExp('[^a-z0-9]'), '') ?? 'key',
    };
    final name = key.name.toLowerCase().replaceAll(RegExp('[^a-z0-9]+'), '_').replaceAll(RegExp(r'^_|_$'), '');
    return name.isEmpty ? 'id_$kind' : 'id_${kind}_$name';
  }

  Widget _withCertificate(BuildContext context, KeyEntry key, Widget details) {
    final certificate = key.certificate == null ? null : readCertificate(key.certificate!);
    if (certificate == null) return details;
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final date = DateFormat.yMMMd(Localizations.localeOf(context).toLanguageTag()).format;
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
    return ListenableBuilder(
      listenable: Listenable.merge([_vault, _shownVaults]),
      builder: (context, _) {
        final changeable = {
          for (final place in _keys)
            if (place.vault.takesChanges) _idOf(place),
        };
        forgetMissing(changeable.contains);
        final forNewKeys = _shownVaults.forNewEntries;
        return endsSelectionFirst(
          Scaffold(
            appBar: selecting
                ? selectionAppBar([
                    ?copySelectedToVault(context, _selectedKeys),
                    SelectionAction(
                      'deleteSelected',
                      Icons.delete_outline_rounded,
                      t.deleteAction,
                      deleteSelected,
                      danger: true,
                    ),
                  ])
                : AppBar(
                    title: Text(t.keysTitle),
                    actions: [
                      HeaderAddButton(
                        key: const ValueKey('addKey'),
                        label: t.addKey,
                        onPressed: forNewKeys == null ? null : () => _add(forNewKeys),
                      ),
                      const SizedBox(width: 8),
                    ],
                  ),
            body: withVaultSwitcher(
              _vault,
              FileDrop(
                label: t.dropToImportKey,
                onDropped: forNewKeys == null ? null : _dropped,
                child: _list(context),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _list(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final shown = _shown;
    if (_keys.isEmpty && _query.isEmpty) {
      return EmptyPage(text: canDropFiles && _shownVaults.forNewEntries != null ? t.noKeysYetDrop : t.noKeysYet);
    }
    return ListView(
      padding: listPadding(context),
      children: [
        ListSearch(
          fieldKey: const ValueKey('searchKeys'),
          hint: t.searchKeys,
          onChanged: (v) => setState(() => _query = v),
        ),
        if (shown.isEmpty) Text(t.noMatches, style: TextStyle(color: c.muted)),
        ItemGrid(
          minWidth: 420,
          children: [
            for (final place in shown)
              DeviceKeyStateBuilder(
                key: ValueKey(_idOf(place)),
                vault: place.vault,
                keyEntry: place.entry,
                builder: (context, deviceKeyState) => _card(context, place, deviceKeyState),
              ),
          ],
        ),
      ],
    );
  }

  Widget _card(BuildContext context, KeyPlace place, DeviceKeyState? deviceKeyState) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final (:vault, entry: key) = place;
    final id = _idOf(place), info = _info(place), changeable = vault.takesChanges;
    return ItemCard(
      key: ValueKey('key-${key.name}'),
      tapKey: ValueKey('openKey-${key.name}'),
      selected: selected.contains(id),
      onTap: () {
        if (!changeable || !tapSelects(id)) showKeyDetails(context, vault, key.id);
      },
      onLongPress: changeable ? () => toggleSelected(id) : null,
      icon: Icons.key_rounded,
      iconColor: info == null ? c.danger : null,
      title: key.name,
      subtitle: withVaultBadge(
        vault,
        info == null
            ? Text(t.keyUnreadable, style: TextStyle(color: c.danger))
            : _withCertificate(
                context,
                key,
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '${info.type}\n${info.fingerprint}',
                      textDirection: TextDirection.ltr,
                      textAlign: Directionality.of(context) == TextDirection.rtl ? TextAlign.right : TextAlign.left,
                      style: const TextStyle(
                        fontFamily: 'JetBrainsMono',
                        fontSize: 11.5,
                        height: 1.4,
                        fontFeatures: everyCharacterApart,
                      ),
                    ),
                    if (key.deviceKey case final deviceKey?)
                      DeviceKeyPlace(key: ValueKey('deviceKey-${key.name}'), device: deviceKey, state: deviceKeyState),
                  ],
                ),
              ),
      ),
      trailing: _menu(context, place, info, deviceKeyState),
    );
  }

  Widget _menu(BuildContext context, KeyPlace place, KeyInfo? info, DeviceKeyState? deviceKeyState) {
    final t = AppLocalizations.of(context);
    final (:vault, entry: key) = place;
    final changeable = vault.takesChanges;
    return ActionMenuButton<String>(
      key: ValueKey('keyMenu-${key.name}'),
      iconSize: 18,
      iconColor: context.colors.muted,
      onSelected: (action) async {
        switch (action) {
          case 'details':
            await showKeyDetails(context, vault, key.id);
          case 'copy':
            await Clipboard.setData(ClipboardData(text: info!.publicKey));
            _message(t.publicKeyCopied);
          case 'install':
            await showInstallKey(context, vault, key, info!.publicKey, connect: widget.connect!, check: widget.check!);
          case 'export':
            await _export(place);
          case 'replace':
            await _replace(place);
          case 'certificate':
            await showDialog<void>(
              context: context,
              builder: (_) => _AddCertificate(vault: vault, keyEntry: key, files: widget.files),
            );
          case 'removeCertificate':
            await changeUnlessReplaced(vault, key, {'certificate': null});
          case 'copyToVault':
            await copyToVaultWithDialog(context, vault, [key]);
          case 'delete':
            await _delete([place]);
          case 'select':
            toggleSelected(_idOf(place));
        }
      },
      itemBuilder: (_) => [
        PopupMenuItem(
          key: const ValueKey('keyDetails'),
          value: 'details',
          child: MenuLabel(Icons.info_outline_rounded, t.keyDetailsTitle),
        ),
        if (info != null) ...[
          PopupMenuItem(
            key: const ValueKey('copyPublicKey'),
            value: 'copy',
            child: MenuLabel(Icons.copy_rounded, t.copyPublicKey),
          ),
          if (widget.connect != null &&
              widget.check != null &&
              (key.deviceKey == null || deviceKeyState == DeviceKeyState.here))
            PopupMenuItem(
              key: const ValueKey('installKey'),
              value: 'install',
              child: MenuLabel(Icons.upload_rounded, t.installKey),
            ),
          if (changeable) ...[
            if (key.privateKey != null)
              PopupMenuItem(
                key: const ValueKey('exportKey'),
                value: 'export',
                child: MenuLabel(Icons.ios_share_rounded, t.exportKey),
              ),
            if (key.certificate == null)
              PopupMenuItem(
                key: const ValueKey('addCertificate'),
                value: 'certificate',
                child: MenuLabel(Icons.workspace_premium_outlined, t.addCertificate),
              )
            else
              PopupMenuItem(
                key: const ValueKey('removeCertificate'),
                value: 'removeCertificate',
                child: MenuLabel(Icons.remove_circle_outline_rounded, t.removeCertificate),
              ),
          ],
        ],
        if (changeable) ...[
          if (key.privateKey != null)
            PopupMenuItem(
              key: const ValueKey('replaceKey'),
              value: 'replace',
              child: MenuLabel(Icons.autorenew_rounded, t.replaceKey),
            ),
          if (mayCopyToVault(place))
            PopupMenuItem(
              key: const ValueKey('keyCopyToVault'),
              value: 'copyToVault',
              child: MenuLabel(Icons.content_copy_rounded, t.copyToVault),
            ),
          PopupMenuItem(
            key: const ValueKey('selectItem'),
            value: 'select',
            child: MenuLabel(Icons.check_circle_outline_rounded, t.selectAction),
          ),
          PopupMenuItem(key: const ValueKey('deleteKey'), value: 'delete', child: MenuLabel.delete(t.deleteAction)),
        ],
      ],
    );
  }
}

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
    final file = await readKeyFile(picked.first);
    if (!mounted) return;
    final unreadable = AppLocalizations.of(context).certificateFileUnreadable(file.name);
    setState(() {
      _problem = file.text == null ? unreadable : null;
      if (file.text case final text?) _text.text = text;
    });
  }

  Future<void> _save() async {
    final t = AppLocalizations.of(context);
    final key = widget.vault.entry<KeyEntry>(widget.keyEntry.id);
    if (key == null) return Navigator.pop(context);
    final certificate = readCertificate(_text.text);
    if (certificate == null) {
      setState(() => _problem = t.certificateUnreadable);
      return;
    }
    if (!certificateMatches(certificate, key.publicKey ?? readKey(key.privateKey!)?.publicKey ?? '')) {
      setState(() => _problem = t.certificateOtherKey);
      return;
    }
    await changeUnlessReplaced(widget.vault, key, {'certificate': _text.text.trim()});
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
