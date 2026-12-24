import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../vault/models.dart';

class TypedSignIn {
  const TypedSignIn({this.username = '', this.password, this.key});

  final String username;
  final String? password;
  final KeyEntry? key;
}

Future<TypedSignIn?> showSignInDialog(
  BuildContext context, {
  required String label,
  bool askUsername = false,
  bool askPassword = true,
  List<KeyEntry> keys = const [],
}) => showDialog<TypedSignIn>(
  context: context,
  builder: (_) => _SignInDialog(label: label, askUsername: askUsername, askPassword: askPassword, keys: keys),
);

class _SignInDialog extends StatefulWidget {
  const _SignInDialog({required this.label, required this.askUsername, required this.askPassword, required this.keys});

  final String label;
  final bool askUsername;
  final bool askPassword;
  final List<KeyEntry> keys;

  @override
  State<_SignInDialog> createState() => _SignInDialogState();
}

class _SignInDialogState extends State<_SignInDialog> {
  final _username = TextEditingController();
  final _password = TextEditingController();
  KeyEntry? _key;

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  bool get _ready => !widget.askUsername || _username.text.trim().isNotEmpty;

  void _submit() {
    if (!_ready) return;
    Navigator.pop(
      context,
      TypedSignIn(
        username: _username.text.trim(),
        password: widget.askPassword && _key == null ? _password.text : null,
        key: _key,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(widget.askPassword ? t.passwordFor(widget.label) : t.usernameFor(widget.label)),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.askUsername)
                Padding(
                  padding: const EdgeInsets.only(top: 6, bottom: 12),
                  child: TextField(
                    key: const ValueKey('askUsername'),
                    controller: _username,
                    autofocus: true,
                    autocorrect: false,
                    textDirection: TextDirection.ltr,
                    onChanged: (_) => setState(() {}),
                    onSubmitted: widget.askPassword ? null : (_) => _submit(),
                    decoration: InputDecoration(labelText: t.usernameLabel),
                  ),
                ),
              if (widget.askPassword && widget.keys.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6, bottom: 12),
                  child: DropdownButtonFormField<KeyEntry?>(
                    key: const ValueKey('askKey'),
                    isExpanded: true,
                    decoration: InputDecoration(labelText: t.keyLabel),
                    items: [
                      DropdownMenuItem(value: null, child: Text(t.noKeyUsePassword)),
                      for (final k in widget.keys) DropdownMenuItem(value: k, child: Text(k.name)),
                    ],
                    onChanged: (v) => setState(() => _key = v),
                  ),
                ),
              if (widget.askPassword && _key == null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: TextField(
                    key: const ValueKey('askPassword'),
                    controller: _password,
                    obscureText: true,
                    autofocus: !widget.askUsername,
                    textDirection: TextDirection.ltr,
                    onSubmitted: (_) => _submit(),
                    decoration: InputDecoration(labelText: t.passwordLabel),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(
          key: const ValueKey('askConnect'),
          onPressed: _ready ? _submit : null,
          child: Text(t.connectButton),
        ),
      ],
    );
  }
}
