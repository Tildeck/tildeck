import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';

Future<String?> askMasterPassword(
  BuildContext context, {
  required String title,
  required String action,
  String? body,
}) => showDialog<String>(
  context: context,
  builder: (_) => _MasterPasswordDialog(title: title, action: action, body: body),
);

class _MasterPasswordDialog extends StatefulWidget {
  const _MasterPasswordDialog({required this.title, required this.action, this.body});

  final String title;
  final String action;
  final String? body;

  @override
  State<_MasterPasswordDialog> createState() => _MasterPasswordDialogState();
}

class _MasterPasswordDialogState extends State<_MasterPasswordDialog> {
  final _password = TextEditingController();

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.body case final body?) ...[Text(body), const SizedBox(height: 18)],
              TextField(
                key: const ValueKey('signInAgainPassword'),
                controller: _password,
                obscureText: true,
                autofocus: true,
                textDirection: TextDirection.ltr,
                onSubmitted: (_) => Navigator.pop(context, _password.text),
                decoration: InputDecoration(
                  labelText: t.masterPasswordLabel,
                  helperText: t.masterPasswordProof,
                  helperMaxLines: 3,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(
          key: const ValueKey('masterPasswordContinue'),
          onPressed: () => Navigator.pop(context, _password.text),
          child: Text(widget.action),
        ),
      ],
    );
  }
}
