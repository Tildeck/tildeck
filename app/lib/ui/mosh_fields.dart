import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../mosh/start.dart';
import '../theme.dart';
import '../vault/host_settings.dart';
import 'session_fields.dart';

String usualMoshCommand(GroupSettings group) => group.moshCommand?.value ?? defaultMoshCommand;

String? moshCommandOf(String text, GroupSettings group) {
  final command = text.trim();
  return command.isEmpty || command == usualMoshCommand(group) ? null : command;
}

class MoshFields extends StatelessWidget {
  const MoshFields({
    super.key,
    required this.value,
    required this.inherited,
    required this.onChanged,
    required this.command,
    this.indirect = false,
    this.note,
  });

  final bool? value;
  final GroupSettings inherited;
  final ValueChanged<bool?> onChanged;
  final TextEditingController command;
  final bool indirect;
  final String? note;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final fromGroup = indirect ? null : inherited.mosh;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InheritedSwitch(
          fieldKey: const ValueKey('mosh'),
          title: 'Mosh',
          help: [t.moshHelp, ?note].join(' '),
          value: value,
          inherited: fromGroup,
          onChanged: onChanged,
        ),
        if (value ?? fromGroup?.value ?? false) ...[
          if (indirect) ...[
            Text(t.moshNotThroughJump, style: TextStyle(color: c.danger, fontSize: 12.5, height: 1.4)),
            const SizedBox(height: 14),
          ],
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
                hintText: usualMoshCommand(inherited),
                hintTextDirection: TextDirection.ltr,
                helperText: t.moshCommandHelp,
                helperMaxLines: 3,
              ),
            ),
          ),
        ],
      ],
    );
  }
}
