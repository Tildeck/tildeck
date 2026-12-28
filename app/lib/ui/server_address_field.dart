import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';

const _https = 'https://', _http = 'http://';

String serverName(String address) => address.startsWith(_https) ? address.substring(_https.length) : address;

class ServerAddressField extends StatelessWidget {
  const ServerAddressField({
    super.key,
    this.fieldKey,
    required this.controller,
    required this.allowsLocalHttp,
    required this.enabled,
    this.onSubmitted,
  });

  final Key? fieldKey;
  final TextEditingController controller;
  final bool allowsLocalHttp;
  final bool enabled;
  final VoidCallback? onSubmitted;

  bool _isLocalHttp(String text) => allowsLocalHttp && text.toLowerCase().startsWith(_http);

  TextEditingValue _withoutScheme(TextEditingValue _, TextEditingValue typed) {
    final scheme = RegExp('^\\s*https?://', caseSensitive: false).stringMatch(typed.text);
    if (scheme == null || _isLocalHttp(typed.text)) return typed;
    final text = typed.text.substring(scheme.length);
    final cursor = (typed.selection.end - scheme.length).clamp(0, text.length);
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: cursor),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return ValueListenableBuilder(
      valueListenable: controller,
      builder: (context, typed, _) {
        final scheme = _isLocalHttp(typed.text)
            ? null
            : Text(
                _https,
                textDirection: TextDirection.ltr,
                style: TextStyle(color: context.colors.ink, fontWeight: FontWeight.w600),
              );
        return TextFormField(
          key: fieldKey,
          controller: controller,
          textDirection: TextDirection.ltr,
          textAlign: TextAlign.left,
          keyboardType: TextInputType.url,
          autocorrect: false,
          enableSuggestions: false,
          enabled: enabled,
          inputFormatters: [TextInputFormatter.withFunction(_withoutScheme)],
          validator: (v) => (v ?? '').trim().isEmpty ? t.fieldRequired : null,
          onFieldSubmitted: (_) => onSubmitted?.call(),
          decoration: InputDecoration(
            labelText: t.serverAddressLabel,
            hintText: t.serverAddressHint,
            hintTextDirection: TextDirection.ltr,
            floatingLabelBehavior: FloatingLabelBehavior.always,
            prefix: rtl ? null : scheme,
            suffix: rtl ? scheme : null,
          ),
        );
      },
    );
  }
}
