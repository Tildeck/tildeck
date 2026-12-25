import 'dart:io';

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../platform/security_keys.dart';
import '../ssh/security_key_pair.dart';
import '../theme.dart';
import '../vault/vault.dart';
import '../vault/when_unlocked.dart';
import 'asks_before_closing.dart';
import 'key_editor.dart' show addKey, busyLabel, dialogProblem;
import 'security_key_dialog.dart';

Future<String?> showSecurityKeyCreator(BuildContext context, Vault vault, SecurityKeys keys) => showDialog<String>(
  context: context,
  builder: (_) => _CreateSecurityKey(vault: vault, keys: keys),
);

class _CreateSecurityKey extends StatefulWidget {
  const _CreateSecurityKey({required this.vault, required this.keys});

  final Vault vault;
  final SecurityKeys keys;

  @override
  State<_CreateSecurityKey> createState() => _CreateSecurityKeyState();
}

class _CreateSecurityKeyState extends State<_CreateSecurityKey> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  var _kind = SecurityKeyKind.ed25519;
  var _needsPin = false;
  var _working = false;
  var _notSaved = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    if (_working || !_form.currentState!.validate()) return;
    setState(() {
      _working = true;
      _notSaved = false;
    });
    final name = _name.text.trim();
    try {
      await widget.keys.prompts.run(() async {
        if (!mounted) return;
        final key = await askSecurityKeyToCreate(context, widget.keys, _kind, needsPin: _needsPin, name: name);
        if (key == null || !widget.vault.isUnlocked) return;
        final entry = await addKey(widget.vault, name: name, pem: key.toPem());
        if (mounted) Navigator.pop(context, entry.id);
      });
    } on FileSystemException {
      if (mounted) setState(() => _notSaved = true);
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final help = TextStyle(color: context.colors.muted, fontSize: 12.5, height: 1.4);
    return AsksBeforeClosing(
      typedIn: [_name],
      hasTyped: () => !_working && _name.text.isNotEmpty,
      child: AlertDialog(
        title: Text(t.createOnSecurityKey),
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
                  TextFormField(
                    key: const ValueKey('keyName'),
                    controller: _name,
                    autofocus: true,
                    enabled: !_working,
                    validator: (v) => (v ?? '').trim().isEmpty ? t.fieldRequired : null,
                    onFieldSubmitted: (_) => _create(),
                    decoration: InputDecoration(labelText: t.keyNameLabel),
                  ),
                  const SizedBox(height: 14),
                  SegmentedButton<SecurityKeyKind>(
                    key: const ValueKey('keyKind'),
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: SecurityKeyKind.ed25519, label: Text('Ed25519')),
                      ButtonSegment(value: SecurityKeyKind.ecdsa, label: Text('ECDSA')),
                    ],
                    selected: {_kind},
                    onSelectionChanged: _working ? null : (kinds) => setState(() => _kind = kinds.first),
                  ),
                  const SizedBox(height: 8),
                  Text(switch (_kind) {
                    SecurityKeyKind.ed25519 => t.keyEd25519Help,
                    SecurityKeyKind.ecdsa => t.securityKeyEcdsaHelp,
                  }, style: help),
                  const SizedBox(height: 6),
                  SwitchListTile(
                    key: const ValueKey('securityKeyAsksPin'),
                    contentPadding: EdgeInsets.zero,
                    title: Text(t.securityKeyPinSwitch),
                    value: _needsPin,
                    onChanged: _working ? null : (on) => setState(() => _needsPin = on),
                  ),
                  const SizedBox(height: 6),
                  Text(t.createOnSecurityKeyHelp, style: help),
                  if (_notSaved) dialogProblem(context, t.vaultNotCreated),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: _working ? null : () => Navigator.maybePop(context), child: Text(t.cancel)),
          FilledButton(
            key: const ValueKey('createOnSecurityKey'),
            onPressed: _working ? null : _create,
            child: busyLabel(_working, t.create),
          ),
        ],
      ),
    );
  }
}
