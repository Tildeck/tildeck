import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/autocomplete.dart';
import '../ssh/terminal_session.dart';
import '../theme.dart';
import '../vault/models.dart';

typedef PasswordOffer = ({String? identity, String password});

List<PasswordOffer> passwordOffers(TerminalSession session, List<IdentityEntry> identities) =>
    session.offersPasswords ? savedPasswords(session, identities) : const [];

List<PasswordOffer> savedPasswords(TerminalSession session, List<IdentityEntry> identities) {
  final seen = <String>{};
  final sameUser = [
    for (final i in identities)
      if (i.username == session.target.username) i,
  ];
  return [
    if (session.target.password case final password? when password.isNotEmpty && seen.add(password))
      (identity: null, password: password),
    for (final i in {...sameUser, ...identities})
      if (i.password case final password? when password.isNotEmpty && seen.add(password))
        (identity: i.name, password: password),
  ];
}

IconData suggestionIcon(SuggestionKind kind) => switch (kind) {
  SuggestionKind.command => Icons.history_rounded,
  SuggestionKind.snippet => Icons.code_rounded,
  SuggestionKind.file => Icons.insert_drive_file_outlined,
  SuggestionKind.folder => Icons.folder_outlined,
  SuggestionKind.option => Icons.tune_rounded,
  SuggestionKind.value => Icons.label_outline_rounded,
};

String firstLineOf(String command) =>
    command.contains('\n') ? '${command.split('\n').first.trimRight()} \u2026' : command;

class SignInBar extends StatelessWidget {
  const SignInBar({
    super.key,
    required this.username,
    required this.onUsername,
    required this.passwords,
    required this.onPassword,
  });

  final String? username;
  final VoidCallback onUsername;
  final List<PasswordOffer> passwords;
  final ValueChanged<String> onPassword;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return _ChipBar(
      children: [
        if (username case final username?)
          ActionChip(
            key: const ValueKey('fillUsername'),
            avatar: Icon(Icons.person_rounded, size: 16, color: c.brand),
            label: Text(t.fillUsername(username)),
            onPressed: onUsername,
          ),
        for (final (i, offer) in passwords.indexed)
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 6),
            child: ActionChip(
              key: ValueKey(i == 0 ? 'fillPassword' : 'fillPassword-$i'),
              avatar: Icon(Icons.key_rounded, size: 16, color: c.brand),
              label: Text(offer.identity == null ? t.fillPassword : t.fillPasswordOf(offer.identity!)),
              onPressed: () => onPassword(offer.password),
            ),
          ),
      ],
    );
  }
}

class SuggestionBar extends StatelessWidget {
  const SuggestionBar({
    super.key,
    required this.suggestions,
    required this.marked,
    required this.showsKeys,
    required this.onSuggestion,
  });

  final List<Suggestion> suggestions;
  final int marked;
  final bool showsKeys;
  final ValueChanged<Suggestion> onSuggestion;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return _ChipBar(
      children: [
        for (final (i, s) in suggestions.indexed)
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 6),
            child: ActionChip(
              key: ValueKey('suggestion-$i'),
              tooltip: s.description,
              side: BorderSide(color: i == marked ? c.brand : c.line, width: i == marked ? 2 : 1),
              backgroundColor: i == marked ? c.brand.withValues(alpha: 0.16) : null,
              avatar: Icon(suggestionIcon(s.kind), size: 16),
              label: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 320),
                    child: Text(
                      firstLineOf(s.label),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textDirection: TextDirection.ltr,
                      style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13),
                    ),
                  ),
                  if (showsKeys && i == (marked < 0 ? 0 : marked)) ...[
                    const SizedBox(width: 8),
                    Text(
                      '\u2192',
                      textDirection: TextDirection.ltr,
                      style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, color: c.muted),
                    ),
                  ],
                ],
              ),
              onPressed: () => onSuggestion(s),
            ),
          ),
      ],
    );
  }
}

class _ChipBar extends StatelessWidget {
  const _ChipBar({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Material(
    color: context.colors.surface,
    child: SizedBox(
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        children: children,
      ),
    ),
  );
}
