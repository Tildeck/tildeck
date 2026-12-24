import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../vault/vault.dart';
import 'choice_field.dart';
import 'key_editor.dart';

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
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: ChoiceField(
            fieldKey: fieldKey,
            label: t.keyLabel,
            value: value,
            options: {for (final k in vault.keys) k.id: k.name},
            emptyLabel: emptyLabel,
            inherited: inherited,
            onChanged: onChanged,
          ),
        ),
        const SizedBox(width: 4),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: PopupMenuButton<Future<String?> Function()>(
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
                child: Text(t.generateKey),
              ),
              PopupMenuItem(
                key: ValueKey('${owner}ImportKey'),
                value: () => showKeyEditor(context, vault),
                child: Text(t.importKey),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
