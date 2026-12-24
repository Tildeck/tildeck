import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';

Future<String?> showNameDialog(
  BuildContext context, {
  required String title,
  required String label,
  String initial = '',
  String? help,
  String? Function(String name)? problemWith,
}) => showDialog<String>(
  context: context,
  builder: (_) => _NameDialog(title: title, label: label, initial: initial, help: help, problemWith: problemWith),
);

class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.title, required this.label, required this.initial, this.help, this.problemWith});

  final String title;
  final String label;
  final String initial;
  final String? help;
  final String? Function(String name)? problemWith;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _name = TextEditingController(text: widget.initial)
    ..selection = TextSelection(baseOffset: 0, extentOffset: widget.initial.length);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _name.text.trim();
    if (name.isEmpty || widget.problemWith?.call(name) != null) return;
    Navigator.pop(context, name);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final name = _name.text.trim();
    final problem = name.isEmpty ? null : widget.problemWith?.call(name);
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 360,
        child: TextField(
          key: const ValueKey('newName'),
          controller: _name,
          autofocus: true,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _submit(),
          decoration: InputDecoration(
            labelText: widget.label,
            helperText: widget.help,
            helperMaxLines: 3,
            errorText: problem,
            errorMaxLines: 3,
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(
          key: const ValueKey('confirmName'),
          onPressed: name.isEmpty || problem != null ? null : _submit,
          child: Text(t.save),
        ),
      ],
    );
  }
}
