import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../vault/device_keys.dart';
import '../vault/vault.dart';
import 'action_menu.dart';
import 'choice_field.dart';
import 'device_key.dart';
import 'key_editor.dart';
import 'security_key_creator.dart';
import 'security_key_dialog.dart';

class KeyField extends StatelessWidget {
  const KeyField({
    super.key,
    required this.fieldKey,
    required this.owner,
    required this.vault,
    required this.value,
    required this.emptyLabel,
    this.inherited,
    required this.onChanged,
  });

  final Key fieldKey;
  final String owner;
  final Vault vault;
  final String? value;
  final String emptyLabel;
  final String? inherited;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final holdsHardwareKeys = vault is PersonalVault;
    final securityKeys = holdsHardwareKeys ? SecurityKeysScope.of(context) : null;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: ChoiceField(
            fieldKey: fieldKey,
            label: t.keyLabel,
            value: value,
            options: {for (final k in vault.keys) k.id: keyLabel(t, k)},
            emptyLabel: emptyLabel,
            inherited: inherited,
            onChanged: onChanged,
          ),
        ),
        const SizedBox(width: 4),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: ActionMenuButton<Future<String?> Function()>(
            key: ValueKey('${owner}AddKey'),
            tooltip: t.addKey,
            icon: const Icon(Icons.add),
            onSelected: (add) async {
              final id = await add();
              if (id != null) onChanged(id);
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                key: ValueKey('${owner}GenerateKey'),
                value: () => showKeyGenerator(context, vault),
                child: MenuLabel(Icons.auto_awesome_outlined, t.generateKey),
              ),
              PopupMenuItem(
                key: ValueKey('${owner}ImportKey'),
                value: () => showKeyEditor(context, vault),
                child: MenuLabel(Icons.download_rounded, t.importKey),
              ),
              if (holdsHardwareKeys && DeviceKeys.of(vault.personal).supported)
                PopupMenuItem(
                  key: ValueKey('${owner}DeviceKey'),
                  value: () => showDeviceKeyCreator(context, vault),
                  child: MenuLabel(Icons.phonelink_lock_rounded, t.deviceKeyCreate),
                ),
              if (securityKeys != null)
                PopupMenuItem(
                  key: ValueKey('${owner}SecurityKey'),
                  value: () => showSecurityKeyCreator(context, vault, securityKeys),
                  child: MenuLabel(Icons.usb_rounded, t.createOnSecurityKey),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
