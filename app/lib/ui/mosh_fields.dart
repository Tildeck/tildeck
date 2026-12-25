import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../mosh/start.dart';
import '../theme.dart';
import '../vault/host_settings.dart';
import 'session_fields.dart';

class MoshFields extends StatelessWidget {
  const MoshFields({
    super.key,
    required this.value,
    required this.inherited,
    required this.onChanged,
    required this.command,
    required this.onCommand,
    this.indirect = false,
    this.note,
  });

  final bool? value;
  final GroupSettings inherited;
  final ValueChanged<bool?> onChanged;
  final String? command;
  final ValueChanged<String?> onCommand;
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
            child: _MoshCommand(
              own: command,
              usual: inherited.moshCommand?.value ?? defaultMoshCommand,
              onChanged: onCommand,
            ),
          ),
        ],
      ],
    );
  }
}

class _MoshCommand extends StatefulWidget {
  const _MoshCommand({required this.own, required this.usual, required this.onChanged});

  final String? own;
  final String usual;
  final ValueChanged<String?> onChanged;

  @override
  State<_MoshCommand> createState() => _MoshCommandState();
}

class _MoshCommandState extends State<_MoshCommand> {
  late final _text = TextEditingController(text: widget.own ?? widget.usual);

  String? get _own => switch (_text.text.trim()) {
    '' => null,
    final typed => typed == widget.usual ? null : typed,
  };

  @override
  void didUpdateWidget(_MoshCommand old) {
    super.didUpdateWidget(old);
    if (_own != widget.own) _text.text = widget.own ?? widget.usual;
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return TextFormField(
      key: const ValueKey('moshCommand'),
      controller: _text,
      textDirection: TextDirection.ltr,
      autocorrect: false,
      minLines: 1,
      maxLines: 3,
      style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13),
      onChanged: (_) => widget.onChanged(_own),
      decoration: InputDecoration(
        labelText: t.moshCommandLabel,
        hintText: widget.usual,
        hintTextDirection: TextDirection.ltr,
        helperText: t.moshCommandHelp,
      ),
    );
  }
}
