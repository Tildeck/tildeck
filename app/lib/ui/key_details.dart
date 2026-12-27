import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';
import '../ssh/keys.dart';
import '../ssh/private_keys.dart';
import '../theme.dart';
import '../vault/key_passphrases.dart';
import '../vault/models.dart';
import '../vault/usage.dart';
import '../vault/vault.dart';
import 'device_key.dart';
import 'entry_users.dart';
import 'form_section.dart';
import 'key_editor.dart' show busyLabel;
import 'key_passphrase_dialog.dart';
import 'vault_switcher.dart';

Future<void> showKeyDetails(BuildContext context, Vault vault, String keyId) => showDialog<void>(
  context: context,
  builder: (_) => _KeyDetails(vault: vault, keyId: keyId),
);

class _KeyDetails extends StatefulWidget {
  const _KeyDetails({required this.vault, required this.keyId});

  final Vault vault;
  final String keyId;

  @override
  State<_KeyDetails> createState() => _KeyDetailsState();
}

class _KeyDetailsState extends State<_KeyDetails> {
  late final _name = TextEditingController(text: _key?.name);

  KeyEntry? get _key => widget.vault.entry<KeyEntry>(widget.keyId);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _rename() async {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    final key = _key;
    if (key != null && name != key.name) await changeUnlessReplaced(widget.vault, key, {'name': name});
    if (mounted) Navigator.pop(context);
  }

  Future<void> _setSaved(KeyEntry key, bool save) async {
    if (save) {
      final typed = KeyPassphrases.of(widget.vault)[key];
      if (typed == null) {
        await askKeyPassphrase(context, widget.vault, key, save: true);
      } else {
        await changeUnlessReplaced(widget.vault, key, {'passphrase': typed});
      }
    } else {
      KeyPassphrases.of(widget.vault).remember(key.privateKey!, key.passphrase!);
      await changeUnlessReplaced(widget.vault, key, {'passphrase': null});
    }
  }

  Future<void> _change(KeyEntry key) async {
    final current = await keyPassphraseFor(context, widget.vault, key);
    if (current == null || !mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => _ChangePassphrase(vault: widget.vault, keyEntry: key, current: current),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return ListenableBuilder(
      listenable: widget.vault,
      builder: (context, _) {
        final key = _key;
        if (key == null) return const SizedBox.shrink();
        final privateKey = key.privateKey;
        final info =
            KeyInfo.ofPublicKey(key.publicKey ?? '') ??
            (privateKey == null ? null : readKey(privateKey, passphrase: key.passphrase));
        final users = EntryUsers.of(widget.vault, {key.id});
        final changeable = widget.vault.takesChanges;
        final protected = privateKey != null && privateKeyIsProtected(privateKey);
        return AlertDialog(
          title: Text(t.keyDetailsTitle),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 6),
                  VaultField(vault: widget.vault, onChanged: null),
                  if (changeable) ...[
                    TextField(
                      key: const ValueKey('renameKey'),
                      controller: _name,
                      onSubmitted: (_) => _rename(),
                      decoration: InputDecoration(labelText: t.keyNameLabel),
                    ),
                    const SizedBox(height: 14),
                  ] else
                    _Detail(t.keyNameLabel, key.name, latin: false),
                  if (info != null) ...[
                    _Detail(t.keyTypeLabel, '${info.type} ${info.bits}'),
                    _Detail(t.hostKeyFingerprint, info.fingerprint, copied: t.copied),
                    if (info.comment.isNotEmpty) _Detail(t.keyCommentLabel, info.comment),
                    _Detail(t.publicKeyLabel, info.publicKey, copied: t.publicKeyCopied, lines: 2),
                  ] else
                    Text(t.keyUnreadable, style: TextStyle(color: c.danger)),
                  if (key.deviceKey case final deviceKey?)
                    DeviceKeyStateBuilder(
                      vault: widget.vault,
                      keyEntry: key,
                      builder: (_, state) => DeviceKeyPlace(device: deviceKey, state: state),
                    )
                  else if (changeable) ...[
                    FormSectionTitle(t.keyPassphraseLabel),
                    if (protected)
                      SwitchListTile(
                        key: const ValueKey('passphraseSaved'),
                        contentPadding: EdgeInsets.zero,
                        title: Text(t.savePassphrase),
                        subtitle: Text(
                          key.passphrase == null ? t.passphraseAsked : t.passphraseSaved,
                          style: TextStyle(color: c.muted, fontSize: 12.5),
                        ),
                        value: key.passphrase != null,
                        onChanged: (v) => _setSaved(key, v),
                      )
                    else
                      Text(t.keyWithoutPassphrase, style: TextStyle(color: c.muted, height: 1.4)),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton.icon(
                        key: const ValueKey('changePassphrase'),
                        icon: const Icon(Icons.password_rounded),
                        label: Text(protected ? t.changeKeyPassphrase : t.setKeyPassphrase),
                        onPressed: () => _change(key),
                      ),
                    ),
                  ],
                  FormSectionTitle(t.usedByTitle),
                  if (users.isEmpty)
                    Text(t.usedByNothing, style: TextStyle(color: c.muted))
                  else
                    EntryUsersList(key: const ValueKey('usedBy'), users: users),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: Text(t.close)),
            if (changeable) FilledButton(key: const ValueKey('saveKeyName'), onPressed: _rename, child: Text(t.save)),
          ],
        );
      },
    );
  }
}

class _Detail extends StatelessWidget {
  const _Detail(this.label, this.value, {this.copied, this.lines = 3, this.latin = true});

  final String label;
  final String value;
  final String? copied;
  final int lines;
  final bool latin;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(label, style: TextStyle(color: c.muted, fontSize: 12)),
                const SizedBox(height: 2),
                Text(
                  value,
                  textDirection: latin ? TextDirection.ltr : null,
                  textAlign: rtl ? TextAlign.right : TextAlign.left,
                  maxLines: lines,
                  overflow: TextOverflow.ellipsis,
                  style: latin
                      ? const TextStyle(
                          fontFamily: 'JetBrainsMono',
                          fontSize: 12,
                          height: 1.4,
                          fontFeatures: everyCharacterApart,
                        )
                      : const TextStyle(fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
          if (copied != null)
            IconButton(
              tooltip: t.copy,
              iconSize: 18,
              icon: const Icon(Icons.copy_rounded),
              onPressed: () async {
                final messenger = ScaffoldMessenger.of(context);
                await Clipboard.setData(ClipboardData(text: value));
                messenger.showSnackBar(SnackBar(content: Text(copied!)));
              },
            ),
        ],
      ),
    );
  }
}

class _ChangePassphrase extends StatefulWidget {
  const _ChangePassphrase({required this.vault, required this.keyEntry, required this.current});

  final Vault vault;
  final KeyEntry keyEntry;
  final String current;

  @override
  State<_ChangePassphrase> createState() => _ChangePassphraseState();
}

class _ChangePassphraseState extends State<_ChangePassphrase> {
  final _next = TextEditingController();
  final _repeat = TextEditingController();
  var _working = false;
  var _differ = false;

  @override
  void dispose() {
    _next.dispose();
    _repeat.dispose();
    super.dispose();
  }

  Future<void> _apply(String next) async {
    if (next != _repeat.text && next.isNotEmpty) return setState(() => _differ = true);
    setState(() => _working = true);
    final key = widget.keyEntry;
    final replaced = AppLocalizations.of(context).keyReplaced(key.name);
    final messenger = ScaffoldMessenger.of(context);
    final typed = KeyPassphrases.of(widget.vault);
    final privateKey = key.privateKey!;
    final pem = (await exportKey(privateKey, passphrase: widget.current, newPassphrase: next)).trim();
    final saved = key.passphrase != null || !privateKeyIsProtected(privateKey);
    if (!saved && next.isNotEmpty) typed.remember(pem, next);
    final changed = await changeUnlessReplaced(widget.vault, key, {
      'private_key': pem,
      'passphrase': saved && next.isNotEmpty ? next : null,
    });
    if (!changed && widget.vault.entry<KeyEntry>(key.id) != null) {
      messenger.showSnackBar(SnackBar(content: Text(replaced)));
    }
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final protected = widget.current.isNotEmpty;
    return AlertDialog(
      title: Text(protected ? t.changeKeyPassphrase : t.setKeyPassphrase),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 6),
            for (final (id, field, label) in [
              ('nextPassphrase', _next, t.nextPassphrase),
              ('repeatPassphrase', _repeat, t.repeatPassphrase),
            ]) ...[
              TextField(
                key: ValueKey(id),
                controller: field,
                obscureText: true,
                autofocus: field == _next,
                textDirection: TextDirection.ltr,
                onChanged: (_) => setState(() => _differ = false),
                decoration: InputDecoration(
                  labelText: label,
                  errorText: _differ && field == _repeat ? t.passphrasesDiffer : null,
                ),
              ),
              const SizedBox(height: 12),
            ],
          ],
        ),
      ),
      actions: [
        if (protected)
          TextButton(
            key: const ValueKey('removePassphrase'),
            onPressed: _working ? null : () => _apply(''),
            child: Text(t.removeKeyPassphrase),
          ),
        TextButton(onPressed: _working ? null : () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(
          key: const ValueKey('savePassphraseChange'),
          onPressed: _working || _next.text.isEmpty ? null : () => _apply(_next.text),
          child: busyLabel(_working, t.save),
        ),
      ],
    );
  }
}
