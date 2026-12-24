import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/private_keys.dart';
import '../theme.dart';
import '../vault/key_passphrases.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'key_editor.dart' show busyLabel, dialogInsets;

/// The passphrase that opens [key]: the saved one, the one typed since the
/// vault opened, or one asked for now. Empty when it needs none, null when
/// the user cancels.
Future<String?> keyPassphraseFor(BuildContext context, Vault vault, KeyEntry key) async {
  final known = KeyPassphrases.of(vault)[key];
  if (known != null) return known;
  if (!privateKeyIsProtected(key.privateKey)) return '';
  return askKeyPassphrase(context, vault, key);
}

Future<String?> askKeyPassphrase(BuildContext context, Vault vault, KeyEntry key, {bool save = false}) =>
    showDialog<String>(
      context: context,
      builder: (_) => _KeyPassphraseDialog(vault: vault, keyEntry: key, save: save),
    );

class _KeyPassphraseDialog extends StatefulWidget {
  const _KeyPassphraseDialog({required this.vault, required this.keyEntry, required this.save});

  final Vault vault;
  final KeyEntry keyEntry;
  final bool save;

  @override
  State<_KeyPassphraseDialog> createState() => _KeyPassphraseDialogState();
}

class _KeyPassphraseDialogState extends State<_KeyPassphraseDialog> {
  final _passphrase = TextEditingController();
  late var _save = widget.save;
  var _working = false;
  var _wrong = false;

  @override
  void dispose() {
    _passphrase.dispose();
    super.dispose();
  }

  Future<void> _open() async {
    final passphrase = _passphrase.text;
    if (passphrase.isEmpty || _working) return;
    setState(() => _working = true);
    final key = widget.keyEntry;
    try {
      await openPrivateKeyInBackground(key.privateKey, passphrase: passphrase);
    } on PrivateKeyException {
      if (mounted) {
        setState(() {
          _working = false;
          _wrong = true;
        });
      }
      return;
    }
    if (_save) {
      final latest = widget.vault.entry<KeyEntry>(key.id) ?? key;
      await widget.vault.put(KeyEntry.fromJson(key.id, {...latest.dataJson(), 'passphrase': passphrase}));
    } else {
      KeyPassphrases.of(widget.vault).remember(key.id, passphrase);
    }
    if (mounted) Navigator.pop(context, passphrase);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return AlertDialog(
      insetPadding: dialogInsets,
      title: Text(t.keyPassphraseTitle(widget.keyEntry.name)),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 6),
            TextField(
              key: const ValueKey('askKeyPassphrase'),
              controller: _passphrase,
              obscureText: true,
              autofocus: true,
              textDirection: TextDirection.ltr,
              onChanged: (_) => setState(() => _wrong = false),
              onSubmitted: (_) => _open(),
              decoration: InputDecoration(
                labelText: t.keyPassphraseLabel,
                errorText: _wrong ? t.keyPassphraseWrong : null,
              ),
            ),
            if (!widget.save)
              SwitchListTile(
                key: const ValueKey('savePassphrase'),
                contentPadding: EdgeInsets.zero,
                title: Text(t.savePassphrase),
                subtitle: Text(t.askPassphraseOnce, style: TextStyle(color: c.muted, fontSize: 12.5)),
                value: _save,
                onChanged: (v) => setState(() => _save = v),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: _working ? null : () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(
          key: const ValueKey('useKeyPassphrase'),
          onPressed: _working ? null : _open,
          child: busyLabel(_working, t.continueButton),
        ),
      ],
    );
  }
}
