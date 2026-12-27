import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/private_keys.dart';
import '../theme.dart';
import '../vault/key_passphrases.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'key_editor.dart' show busyLabel;

Future<String?> keyPassphraseFor(BuildContext context, Vault vault, KeyEntry key) async {
  final known = knownKeyPassphrase(vault, key);
  return known ?? await askKeyPassphrase(context, vault, key);
}

String? knownKeyPassphrase(Vault vault, KeyEntry key) =>
    KeyPassphrases.of(vault)[key] ?? (_isProtected(key.privateKey) ? null : '');

bool _isProtected(String? privateKey) => privateKey != null && privateKeyIsProtected(privateKey);

Future<String?> askKeyPassphrase(BuildContext context, Vault vault, KeyEntry key, {bool save = false}) async {
  final passphrases = KeyPassphrases.of(vault);
  final privateKey = key.privateKey!;
  final typed = await askPassphraseOf(
    context,
    name: key.name,
    privateKey: privateKey,
    alwaysSaves: save,
    maySave: vault.takesChanges,
  );
  if (typed == null) return null;
  if (typed.save) {
    await changeUnlessReplaced(vault, key, {'passphrase': typed.passphrase});
  } else {
    passphrases.remember(privateKey, typed.passphrase);
  }
  return typed.passphrase;
}

Future<KeyUnlock?> askPassphraseOf(
  BuildContext context, {
  required String name,
  required String privateKey,
  bool alwaysSaves = false,
  bool canSkip = false,
  bool maySave = true,
}) => showDialog<KeyUnlock>(
  context: context,
  barrierDismissible: !canSkip,
  builder: (_) => _KeyPassphraseDialog(
    name: name,
    privateKey: privateKey,
    alwaysSaves: alwaysSaves,
    canSkip: canSkip,
    maySave: maySave,
  ),
);

class _KeyPassphraseDialog extends StatefulWidget {
  const _KeyPassphraseDialog({
    required this.name,
    required this.privateKey,
    required this.alwaysSaves,
    required this.canSkip,
    required this.maySave,
  });

  final String name;
  final String privateKey;
  final bool alwaysSaves;
  final bool canSkip;
  final bool maySave;

  @override
  State<_KeyPassphraseDialog> createState() => _KeyPassphraseDialogState();
}

class _KeyPassphraseDialogState extends State<_KeyPassphraseDialog> {
  final _passphrase = TextEditingController();
  late var _save = widget.alwaysSaves || widget.canSkip;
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
    try {
      await openPrivateKeyInBackground(widget.privateKey, passphrase: passphrase);
    } on PrivateKeyException {
      if (mounted) {
        setState(() {
          _working = false;
          _wrong = true;
        });
      }
      return;
    }
    if (mounted) Navigator.pop(context, (passphrase: passphrase, save: _save));
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return AlertDialog(
      title: Text(t.keyPassphraseTitle(widget.name)),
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
            if (!widget.alwaysSaves && widget.maySave)
              SwitchListTile(
                key: const ValueKey('savePassphrase'),
                contentPadding: EdgeInsets.zero,
                title: Text(t.savePassphrase),
                subtitle: Text(
                  widget.canSkip ? t.savePassphraseHelp : t.askPassphraseOnce,
                  style: TextStyle(color: c.muted, fontSize: 12.5),
                ),
                value: _save,
                onChanged: (v) => setState(() => _save = v),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('noKeyPassphrase'),
          onPressed: _working ? null : () => Navigator.pop(context),
          child: Text(widget.canSkip ? t.importSkipKey : t.cancel),
        ),
        FilledButton(
          key: const ValueKey('useKeyPassphrase'),
          onPressed: _working ? null : _open,
          child: busyLabel(_working, t.continueButton),
        ),
      ],
    );
  }
}
