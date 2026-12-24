import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';

class SavedPasswordField extends StatelessWidget {
  const SavedPasswordField({super.key, required this.name, required this.controller, required this.whenEmpty});

  final String name;
  final TextEditingController controller;
  final String whenEmpty;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final saved = controller.text.isNotEmpty;
        return TextFormField(
          key: ValueKey(name),
          controller: controller,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          textDirection: TextDirection.ltr,
          decoration: InputDecoration(
            labelText: t.passwordLabel,
            helperText: saved ? t.passwordKeptInVault : whenEmpty,
            helperMaxLines: 3,
            helperStyle: saved ? TextStyle(color: c.success) : null,
            suffixIcon: saved
                ? IconButton(
                    key: ValueKey('clear-$name'),
                    tooltip: t.forgetPassword,
                    icon: const Icon(Icons.close_rounded, size: 18),
                    onPressed: controller.clear,
                  )
                : null,
          ),
        );
      },
    );
  }
}
