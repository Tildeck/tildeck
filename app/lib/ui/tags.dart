import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/tags.dart';
import '../vault/vault.dart';
import '../vault/when_unlocked.dart';
import 'action_menu.dart';
import 'name_dialog.dart';
import 'suggestions.dart';
import 'undo.dart';

class TagChip extends StatelessWidget {
  const TagChip(this.tag, {super.key, this.selected = false, this.onTap});

  final String tag;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: selected ? c.brand : c.brand.withValues(alpha: 0.1),
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        key: ValueKey('tag-$tag'),
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          child: Text(tag, style: TextStyle(fontSize: 11.5, color: selected ? c.brandContrast : c.brand)),
        ),
      ),
    );
  }
}

class TagsField extends StatefulWidget {
  const TagsField({
    super.key,
    required this.known,
    required this.tags,
    required this.onChanged,
    this.autofocus = false,
  });

  final List<String> known;
  final List<String> tags;
  final ValueChanged<List<String>> onChanged;
  final bool autofocus;

  @override
  State<TagsField> createState() => TagsFieldState();
}

class TagsFieldState extends State<TagsField> {
  final _typed = TextEditingController();
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _typed.addListener(_splitAtCommas);
    _focus.addListener(_addWhenLeft);
  }

  @override
  void dispose() {
    _typed.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _splitAtCommas() {
    if (_typed.text.contains(RegExp('[,;\n]'))) _add(_typed.text);
  }

  void _addWhenLeft() {
    if (!_focus.hasFocus) takeTyped();
  }

  void takeTyped() => _add(_typed.text);

  void _add(String text) {
    final added = [
      for (final part in text.split(RegExp('[,;\n]'))) part.trim(),
    ].fold<List<String>>(widget.tags, withTag);
    if (_typed.text.isNotEmpty) _typed.clear();
    if (added.length != widget.tags.length) widget.onChanged(added);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SuggestionField(
          fieldKey: const ValueKey('hostTags'),
          controller: _typed,
          focusNode: _focus,
          autofocus: widget.autofocus,
          suggestionsFor: (typed) {
            final wanted = typed.trim().toLowerCase();
            return [
              for (final tag in widget.known)
                if (!widget.tags.contains(tag) && tag.toLowerCase().contains(wanted)) tag,
            ];
          },
          onChosen: _add,
          onSubmitted: (text) {
            _add(text);
            _focus.requestFocus();
          },
          decoration: InputDecoration(labelText: t.tagsLabel, hintText: t.addTagHint),
        ),
        if (widget.tags.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final tag in widget.tags)
                InputChip(
                  key: ValueKey('chosenTag-$tag'),
                  label: Text(tag),
                  deleteButtonTooltipMessage: t.removeTag(tag),
                  onDeleted: () => widget.onChanged([...widget.tags.where((x) => x != tag)]),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

Future<void> showTagsDialog(
  BuildContext context,
  List<Vault> vaults, {
  required Set<String> selected,
  required ValueChanged<Set<String>> onChanged,
}) => showDialog<void>(
  context: context,
  builder: (_) => _TagsDialog(vaults: vaults, selected: selected, onChanged: onChanged),
);

class _TagsDialog extends StatefulWidget {
  const _TagsDialog({required this.vaults, required this.selected, required this.onChanged});

  final List<Vault> vaults;
  final Set<String> selected;
  final ValueChanged<Set<String>> onChanged;

  @override
  State<_TagsDialog> createState() => _TagsDialogState();
}

class _TagsDialogState extends State<_TagsDialog> {
  late var _selected = {...widget.selected};

  Iterable<Vault> _changeable(String tag) => widget.vaults.where(
    (vault) => vault.isUnlocked && vault.takesChanges && vault.hosts.any((host) => host.tags.contains(tag)),
  );

  void _select(Set<String> tags) {
    setState(() => _selected = tags);
    widget.onChanged(tags);
  }

  Future<void> _rename(String tag) async {
    final t = AppLocalizations.of(context);
    final name = await showNameDialog(context, title: t.renameTagTitle(tag), label: t.newNameLabel, initial: tag);
    if (name == null || name == tag) return;
    await Future.wait([for (final vault in _changeable(tag)) renameTag(vault, tag, name)]);
    if (mounted && _selected.contains(tag)) _select({..._selected.where((x) => x != tag), name});
  }

  Future<void> _delete(String tag) async {
    final show = undoOf(context);
    final deleted = AppLocalizations.of(context).tagDeleted(tag);
    final takeBacks = await Future.wait([for (final vault in _changeable(tag)) deleteTag(vault, tag)]);
    if (mounted) _select({..._selected.where((x) => x != tag)});
    show(deleted, () => Future.wait([for (final takeBack in takeBacks) takeBack()]));
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return AlertDialog(
      title: Text(t.tagsLabel),
      content: SizedBox(
        width: 380,
        child: ListenableBuilder(
          listenable: Listenable.merge(widget.vaults),
          builder: (context, _) {
            final counts = tagCountsIn(widget.vaults.where((vault) => vault.isUnlocked));
            if (counts.isEmpty) return Text(t.noTagsYet, style: TextStyle(color: c.muted));
            return ListView(
              shrinkWrap: true,
              children: [
                Text(t.tagFilterHelp, style: TextStyle(color: c.muted)),
                const SizedBox(height: 6),
                for (final MapEntry(key: tag, value: count) in counts.entries)
                  Row(
                    children: [
                      Expanded(
                        child: CheckboxListTile(
                          key: ValueKey('filterTag-$tag'),
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          value: _selected.contains(tag),
                          title: Text(tag, overflow: TextOverflow.ellipsis),
                          secondary: Text('$count', style: TextStyle(color: c.muted)),
                          onChanged: (on) =>
                              _select(on == true ? {..._selected, tag} : {..._selected.where((x) => x != tag)}),
                        ),
                      ),
                      if (_changeable(tag).isNotEmpty)
                        ActionMenuButton<VoidCallback>(
                          key: ValueKey('tagMenu-$tag'),
                          tooltip: t.moreActions,
                          iconSize: 18,
                          onSelected: (action) => action(),
                          itemBuilder: (_) => [
                            PopupMenuItem(
                              key: const ValueKey('renameTag'),
                              value: () => _rename(tag),
                              child: MenuLabel(Icons.drive_file_rename_outline_rounded, t.renameAction),
                            ),
                            PopupMenuItem(
                              key: const ValueKey('deleteTag'),
                              value: () => _delete(tag),
                              child: MenuLabel.delete(t.deleteAction),
                            ),
                          ],
                        ),
                    ],
                  ),
              ],
            );
          },
        ),
      ),
      actions: [
        if (_selected.isNotEmpty)
          TextButton(
            key: const ValueKey('clearTagFilter'),
            onPressed: () => _select(const {}),
            child: Text(t.clearFilter),
          ),
        FilledButton(onPressed: () => Navigator.pop(context), child: Text(t.done)),
      ],
    );
  }
}
