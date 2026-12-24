import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'suggestions.dart';

class UsernameField extends StatefulWidget {
  const UsernameField({
    super.key,
    required this.fieldKey,
    required this.vault,
    required this.controller,
    required this.decoration,
    required this.onIdentity,
    this.offersIdentities = true,
  });

  final Key fieldKey;
  final Vault vault;
  final TextEditingController controller;
  final InputDecoration decoration;
  final ValueChanged<IdentityEntry> onIdentity;
  final bool offersIdentities;

  @override
  State<UsernameField> createState() => _UsernameFieldState();
}

class _UsernameFieldState extends State<UsernameField> {
  final _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  Iterable<IdentityEntry> _matching(String typed) {
    final wanted = typed.trim().toLowerCase();
    if (wanted.isEmpty || !widget.offersIdentities) return const [];
    return widget.vault.identities.where(
      (identity) =>
          identity.username.toLowerCase().startsWith(wanted) || identity.name.toLowerCase().startsWith(wanted),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return LayoutBuilder(
      builder: (context, box) => RawAutocomplete<IdentityEntry>(
        textEditingController: widget.controller,
        focusNode: _focus,
        displayStringForOption: (identity) => identity.username,
        optionsBuilder: (value) => _matching(value.text),
        onSelected: widget.onIdentity,
        fieldViewBuilder: (context, controller, focus, _) => TextFormField(
          key: widget.fieldKey,
          controller: controller,
          focusNode: focus,
          textDirection: TextDirection.ltr,
          autocorrect: false,
          decoration: widget.decoration,
        ),
        optionsViewBuilder: (context, choose, identities) => SuggestionList(
          maxWidth: box.maxWidth,
          children: [
            for (final identity in identities)
              ListTile(
                key: ValueKey('suggestIdentity-${identity.name}'),
                dense: true,
                leading: Icon(Icons.badge_outlined, size: 20, color: c.brand),
                title: Text(identity.name),
                subtitle: Text(t.useIdentity(identity.username), style: TextStyle(color: c.muted)),
                onTap: () => choose(identity),
              ),
          ],
        ),
      ),
    );
  }
}
