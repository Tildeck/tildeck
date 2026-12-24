import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/password_rules.dart';

class NewPasswordFields extends StatefulWidget {
  const NewPasswordFields({
    super.key,
    required this.password,
    required this.confirm,
    required this.common,
    required this.enabled,
    this.label,
    this.autofocus = false,
    this.onSubmitted,
    this.passwordKey = const ValueKey('newPassword'),
    this.confirmKey = const ValueKey('newPasswordConfirm'),
  });

  final TextEditingController password;
  final TextEditingController confirm;
  final CommonPasswords common;
  final bool enabled;

  final String? label;
  final bool autofocus;
  final VoidCallback? onSubmitted;
  final Key passwordKey;
  final Key confirmKey;

  @override
  State<NewPasswordFields> createState() => _NewPasswordFieldsState();
}

class _NewPasswordFieldsState extends State<NewPasswordFields> {
  bool _shown = false;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return Column(
      children: [
        TextFormField(
          key: widget.passwordKey,
          controller: widget.password,
          obscureText: !_shown,
          autofocus: widget.autofocus,
          textDirection: TextDirection.ltr,
          enabled: widget.enabled,
          autocorrect: false,
          enableSuggestions: false,
          textInputAction: TextInputAction.next,
          decoration: InputDecoration(
            labelText: widget.label ?? t.newPasswordLabel,
            helper: _StrengthHint(password: widget.password, common: widget.common),
            suffixIcon: IconButton(
              key: const ValueKey('showPassword'),
              tooltip: _shown ? t.hidePassword : t.showPassword,
              icon: Icon(_shown ? Icons.visibility_off_outlined : Icons.visibility_outlined),
              onPressed: () => setState(() => _shown = !_shown),
            ),
          ),
          validator: (v) => switch (checkMasterPassword(v ?? '', widget.common)) {
            PasswordProblem.tooShort => t.pwTooShort,
            PasswordProblem.common => t.pwCommon,
            null => null,
          },
        ),
        const SizedBox(height: 14),
        TextFormField(
          key: widget.confirmKey,
          controller: widget.confirm,
          obscureText: !_shown,
          textDirection: TextDirection.ltr,
          enabled: widget.enabled,
          autocorrect: false,
          enableSuggestions: false,
          onFieldSubmitted: (_) => widget.onSubmitted?.call(),
          decoration: InputDecoration(labelText: t.confirmPasswordLabel),
          validator: (v) => v == widget.password.text ? null : t.pwMismatch,
        ),
      ],
    );
  }
}

class _StrengthHint extends StatelessWidget {
  const _StrengthHint({required this.password, required this.common});

  final TextEditingController password;
  final CommonPasswords common;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return ListenableBuilder(
      listenable: password,
      builder: (context, _) {
        final (String text, int filled, Color color) = switch (checkMasterPassword(password.text, common)) {
          PasswordProblem.tooShort => (t.pwTooShort, 0, c.muted),
          PasswordProblem.common => (t.pwCommon, 1, c.danger),
          null => switch (passwordStrength(password.text)) {
            PasswordStrength.weak => (t.pwWeak, 1, c.danger),
            PasswordStrength.fair => (t.pwFair, 2, c.brand),
            PasswordStrength.strong => (t.pwStrong, 3, c.success),
          },
        };
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < 3; i++)
              Container(
                width: 22,
                height: 4,
                margin: const EdgeInsetsDirectional.only(end: 4, top: 7),
                decoration: BoxDecoration(color: i < filled ? color : c.line, borderRadius: BorderRadius.circular(2)),
              ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                text,
                key: const ValueKey('passwordHint'),
                style: TextStyle(color: c.muted, fontSize: 12.5, height: 1.4),
              ),
            ),
          ],
        );
      },
    );
  }
}
