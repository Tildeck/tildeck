import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../terminal/terminal_themes.dart';
import '../theme.dart';
import '../vault/host_settings.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'action_menu.dart';

String inheritedHint(AppLocalizations t, Inherited<Object> from, String value) => switch (from.identity) {
  null => t.inheritedFromGroup(value, from.group),
  final identity => t.inheritedFromIdentity(value, identity, from.group),
};

class ChoiceField extends StatelessWidget {
  const ChoiceField({
    super.key,
    this.fieldKey,
    required this.label,
    required this.value,
    required this.options,
    required this.emptyLabel,
    this.inherited,
    this.noneLabel,
    this.help,
    required this.onChanged,
  });

  static const none = '';

  static String? idOf(String? value) => value == none ? null : value;

  final Key? fieldKey;
  final String label;
  final String? value;
  final Map<String, String> options;
  final String emptyLabel;
  final String? inherited;
  final String? noneLabel;
  final String? help;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final deleted = value != null && value != none && !options.containsKey(value);
    return DropdownButtonFormField<String?>(
      key: fieldKey,
      initialValue: value,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: label,
        helperText: deleted ? null : help,
        errorText: deleted ? t.choiceDeleted : null,
        contentPadding: context.shape.choicePadding,
      ),
      items: [
        DropdownMenuItem(value: null, child: Text(inherited ?? emptyLabel, overflow: TextOverflow.ellipsis)),
        if (value == none || (inherited != null && noneLabel != null))
          DropdownMenuItem(
            value: none,
            child: Text(noneLabel ?? emptyLabel, overflow: TextOverflow.ellipsis),
          ),
        if (deleted) DropdownMenuItem(value: value, child: Text(t.deletedEntry)),
        for (final MapEntry(key: id, value: name) in options.entries)
          DropdownMenuItem(
            value: id,
            child: Text(name, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: onChanged,
    );
  }
}

class TerminalThemeField extends StatelessWidget {
  const TerminalThemeField({super.key, required this.value, required this.inherited, required this.onChanged});

  final String? value;
  final Inherited<String>? inherited;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return ChoiceField(
      fieldKey: const ValueKey('terminalTheme'),
      label: t.terminalThemeLabel,
      value: themeNamed(value)?.id,
      options: {for (final theme in terminalThemes) theme.id: theme.name},
      emptyLabel: t.themeOfSettings,
      inherited: switch (inherited) {
        final from? when themeNamed(from.value) != null => t.choiceFromGroup(themeById(from.value).name, from.group),
        _ => null,
      },
      onChanged: onChanged,
    );
  }
}

class JumpHostsField extends StatelessWidget {
  const JumpHostsField({
    super.key,
    required this.fieldKey,
    required this.vault,
    required this.candidates,
    required this.hops,
    this.direct = false,
    this.canGoDirect = true,
    this.inherited,
    required this.help,
    required this.onChanged,
  });

  final Key fieldKey;
  final Vault vault;
  final List<HostEntry> candidates;
  final List<String> hops;
  final bool direct;
  final bool canGoDirect;
  final Inherited<List<String>>? inherited;
  final String help;
  final void Function(List<String> hops, {required bool direct}) onChanged;

  String _name(AppLocalizations t, String id) => vault.entry<HostEntry>(id)?.name ?? t.deletedEntry;

  void _choose(String? id) => onChanged([?ChoiceField.idOf(id)], direct: id == ChoiceField.none);

  void _swap(int i, int j) {
    final moved = [...hops]
      ..[i] = hops[j]
      ..[j] = hops[i];
    onChanged(moved, direct: false);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    if (hops.isEmpty) {
      return ChoiceField(
        fieldKey: fieldKey,
        label: t.jumpHostLabel,
        value: direct ? ChoiceField.none : null,
        options: {for (final h in candidates) h.id: h.name},
        emptyLabel: t.directConnection,
        inherited: switch (inherited) {
          null => null,
          final from => t.choiceFromGroup(from.value.map((id) => _name(t, id)).join(', '), from.group),
        },
        noneLabel: canGoDirect ? t.directConnection : null,
        help: help,
        onChanged: _choose,
      );
    }
    final more = [
      for (final h in candidates)
        if (!hops.contains(h.id)) h,
    ];
    return InputDecorator(
      decoration: InputDecoration(
        labelText: t.jumpHostLabel,
        helperText: hops.length > 1 ? t.jumpHostsOrder : help,
        contentPadding: const EdgeInsetsDirectional.fromSTEB(14, 14, 6, 6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (i, id) in hops.indexed)
            Row(
              key: ValueKey('jumpHop-$id'),
              children: [
                if (hops.length > 1)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 10),
                    child: Text(
                      '${i + 1}',
                      style: TextStyle(color: c.muted, fontWeight: FontWeight.w700),
                    ),
                  ),
                Expanded(
                  child: Text(
                    _name(t, id),
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: vault.entry<HostEntry>(id) == null ? c.danger : null),
                  ),
                ),
                if (hops.length > 1) ...[
                  IconButton(
                    key: ValueKey('jumpHopUp-$id'),
                    tooltip: t.moveUp,
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.arrow_upward_rounded, size: 18),
                    onPressed: i == 0 ? null : () => _swap(i, i - 1),
                  ),
                  IconButton(
                    key: ValueKey('jumpHopDown-$id'),
                    tooltip: t.moveDown,
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.arrow_downward_rounded, size: 18),
                    onPressed: i == hops.length - 1 ? null : () => _swap(i, i + 1),
                  ),
                ],
                IconButton(
                  key: ValueKey('jumpHopRemove-$id'),
                  tooltip: t.removeJumpHost,
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.close_rounded, size: 18),
                  onPressed: () => onChanged([...hops.where((x) => x != id)], direct: false),
                ),
              ],
            ),
          if (more.isNotEmpty)
            ActionMenuButton<String>(
              key: const ValueKey('addJumpHost'),
              tooltip: t.addJumpHost,
              onSelected: (id) => onChanged([...hops, id], direct: false),
              itemBuilder: (_) => [for (final h in more) PopupMenuItem(value: h.id, child: Text(h.name))],
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.add_rounded, size: 18, color: c.brand),
                    const SizedBox(width: 6),
                    Text(
                      t.addJumpHost,
                      style: TextStyle(color: c.brand, fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
