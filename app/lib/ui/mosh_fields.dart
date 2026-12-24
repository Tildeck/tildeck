import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../mosh/start.dart';
import '../theme.dart';

String? moshCommandOf(String text) {
  final command = text.trim();
  return command.isEmpty || command == defaultMoshCommand ? null : command;
}

class MoshFields extends StatelessWidget {
  const MoshFields({
    super.key,
    required this.enabled,
    required this.onEnabled,
    required this.command,
    required this.indirect,
  });

  final bool enabled;
  final ValueChanged<bool> onEnabled;
  final TextEditingController command;

  final bool indirect;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          key: const ValueKey('mosh'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Mosh'),
          subtitle: Text(t.moshHelp, style: TextStyle(color: c.muted)),
          value: enabled,
          onChanged: onEnabled,
        ),
        if (enabled && indirect) ...[
          Text(t.moshNotThroughJump, style: TextStyle(color: c.danger, fontSize: 12.5, height: 1.4)),
          const SizedBox(height: 14),
        ],
        if (enabled)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: TextFormField(
              key: const ValueKey('moshCommand'),
              controller: command,
              textDirection: TextDirection.ltr,
              autocorrect: false,
              minLines: 1,
              maxLines: 3,
              style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13),
              decoration: InputDecoration(
                labelText: t.moshCommandLabel,
                hintText: defaultMoshCommand,
                hintTextDirection: TextDirection.ltr,
                helperText: t.moshCommandHelp,
                helperMaxLines: 3,
              ),
            ),
          ),
      ],
    );
  }
}
