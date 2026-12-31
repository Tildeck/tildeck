import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../terminal/key_bar_layout.dart';
import '../terminal/sticky_modifiers.dart';
import '../theme.dart';
import '../vault/vault_crypto.dart';
import 'action_menu.dart';
import 'settings_page.dart';
import 'terminal_key_bar.dart';

String keyGroupName(AppLocalizations t, KeyGroup group) =>
    group.name ??
    switch (group.id) {
      'basic' => t.keyGroupBasic,
      'arrows' => t.keyGroupArrows,
      'tools' => t.keyGroupTools,
      'symbols' => t.keyGroupSymbols,
      'control' => t.keyGroupControl,
      'navigation' => t.keyGroupNavigation,
      'editing' => t.keyGroupEditing,
      _ => t.keyGroupFunctions,
    };

class KeyBarEditorPage extends StatelessWidget {
  const KeyBarEditorPage({super.key, required this.draft});

  final SettingsDraft draft;

  void _set(List<KeyGroup> groups) =>
      draft.setPrefs(draft.prefs.copyWith(keyBar: groups.isEmpty ? const [] : KeyBarLayout(groups).toJson()));

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return Scaffold(
      appBar: AppBar(
        title: Text(t.keyBarTitle),
        actions: [
          ListenableBuilder(
            listenable: draft,
            builder: (context, _) => TextButton(
              key: const ValueKey('restoreKeyBar'),
              onPressed: draft.prefs.keyBar?.isEmpty ?? true ? null : () => _set(const []),
              child: Text(t.restoreDefaults),
            ),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Expanded(
              child: ListenableBuilder(
                listenable: draft,
                builder: (context, _) {
                  final layout = KeyBarLayout.fromJson(draft.prefs.keyBar);
                  final groups = layout.groups;
                  void replace(KeyGroup group) => _set([for (final g in groups) g.id == group.id ? group : g]);
                  return Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 760),
                      child: ReorderableListView(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                        buildDefaultDragHandles: false,
                        header: Padding(
                          padding: const EdgeInsets.fromLTRB(4, 4, 4, 12),
                          child: Text(t.keyBarOrderHelp, style: TextStyle(color: c.muted, fontSize: 13)),
                        ),
                        footer: Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: OutlinedButton.icon(
                            key: const ValueKey('newKeyGroup'),
                            icon: const Icon(Icons.add_rounded),
                            label: Text(t.newGroup),
                            onPressed: () async {
                              final made = await _editGroup(
                                context,
                                KeyGroup(id: VaultCrypto.newId(), name: '', keys: const []),
                              );
                              if (made != null) _set([...groups, made]);
                            },
                          ),
                        ),
                        onReorderItem: (from, to) {
                          final moved = [...groups];
                          final group = moved.removeAt(from);
                          _set(moved..insert(to, group));
                        },
                        children: [
                          for (final (i, group) in groups.indexed)
                            _GroupTile(
                              key: ValueKey('keyGroup-${group.id}'),
                              index: i,
                              group: group,
                              onShown: (shown) => replace(group.copyWith(shown: shown)),
                              onEdit: () async {
                                final edited = await _editGroup(context, group);
                                if (edited != null) replace(edited);
                              },
                              onDelete: () => _set([
                                for (final g in groups)
                                  if (g.id != group.id) g,
                              ]),
                            ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            SaveBar(draft: draft),
          ],
        ),
      ),
    );
  }

  Future<KeyGroup?> _editGroup(BuildContext context, KeyGroup group) => Navigator.of(
    context,
  ).push(MaterialPageRoute<KeyGroup>(fullscreenDialog: true, builder: (_) => _KeyGroupPage(group: group)));
}

class _GroupTile extends StatelessWidget {
  const _GroupTile({
    super.key,
    required this.index,
    required this.group,
    required this.onShown,
    required this.onEdit,
    required this.onDelete,
  });

  final int index;
  final KeyGroup group;
  final ValueChanged<bool> onShown;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final name = keyGroupName(t, group);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: c.raised,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: c.cardLine),
        ),
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(4, 8, 8, 8),
          child: Row(
            children: [
              ReorderableDragStartListener(
                index: index,
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Icon(Icons.drag_indicator_rounded, color: c.muted),
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name, style: const TextStyle(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 6),
                    _KeyChips(keys: group.keys, dimmed: !group.shown),
                  ],
                ),
              ),
              if (group.custom)
                ActionMenuButton<VoidCallback>(
                  key: ValueKey('keyGroupMenu-${group.id}'),
                  onSelected: (run) => run(),
                  itemBuilder: (_) => [
                    PopupMenuItem(value: onEdit, child: MenuLabel(Icons.edit_outlined, t.editAction)),
                    PopupMenuItem(value: onDelete, child: MenuLabel.delete(t.deleteAction)),
                  ],
                ),
              Switch(key: ValueKey('keyGroupShown-${group.id}'), value: group.shown, onChanged: onShown),
            ],
          ),
        ),
      ),
    );
  }
}

class _KeyChips extends StatelessWidget {
  const _KeyChips({required this.keys, this.dimmed = false});

  final List<String> keys;
  final bool dimmed;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final ink = dimmed ? c.muted : c.ink;
    return Wrap(
      spacing: 4,
      runSpacing: 4,
      textDirection: TextDirection.ltr,
      children: [
        for (final id in keys)
          if (BarKey.parse(id) case final key?)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: c.well,
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: c.line),
              ),
              child: switch (key.action) {
                null => Text(
                  key.label,
                  textDirection: TextDirection.ltr,
                  style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5, color: ink),
                ),
                final action => Icon(
                  keyActionIcon(action),
                  size: 14,
                  color: ink,
                  semanticLabel: keyActionName(t, action),
                ),
              },
            ),
      ],
    );
  }
}

class _KeyGroupPage extends StatefulWidget {
  const _KeyGroupPage({required this.group});

  final KeyGroup group;

  @override
  State<_KeyGroupPage> createState() => _KeyGroupPageState();
}

class _KeyGroupPageState extends State<_KeyGroupPage> {
  late final _name = TextEditingController(text: widget.group.name);
  late final _keys = [...widget.group.keys];
  final _text = TextEditingController();
  final _modifiers = StickyModifiers();

  @override
  void dispose() {
    _name.dispose();
    _text.dispose();
    _modifiers.dispose();
    super.dispose();
  }

  void _add(BarKey key) => setState(() => _keys.add(key.id));

  void _addText() {
    if (_text.text.isEmpty) return;
    _add(BarKey.typing(_text.text));
    _text.clear();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final typing = MediaQuery.viewInsetsOf(context).bottom > 0;
    final complete = _name.text.trim().isNotEmpty && _keys.isNotEmpty;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.group.name!.isEmpty ? t.newGroup : t.editKeyGroup),
        actions: [
          TextButton(
            key: const ValueKey('keyGroupDone'),
            onPressed: complete
                ? () => Navigator.pop(context, widget.group.copyWith(name: _name.text.trim(), keys: _keys))
                : null,
            child: Text(t.done),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Expanded(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                    children: [
                      TextField(
                        key: const ValueKey('keyGroupName'),
                        controller: _name,
                        onChanged: (_) => setState(() {}),
                        decoration: InputDecoration(labelText: t.snippetNameLabel),
                      ),
                      const SizedBox(height: 16),
                      Text(t.keyGroupKeysHelp, style: TextStyle(color: c.muted, fontSize: 13)),
                      const SizedBox(height: 10),
                      Container(
                        constraints: const BoxConstraints(minHeight: 60),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: c.well,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: c.line),
                        ),
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          textDirection: TextDirection.ltr,
                          children: [
                            for (final (i, id) in _keys.indexed)
                              KeyButton(
                                keyPrefix: 'group-$i',
                                value: BarKey.parse(id)!,
                                onTap: () => setState(() => _keys.removeAt(i)),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              key: const ValueKey('keyGroupText'),
                              controller: _text,
                              autocorrect: false,
                              textDirection: TextDirection.ltr,
                              style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 14),
                              onSubmitted: (_) => _addText(),
                              decoration: InputDecoration(labelText: t.keyGroupText),
                            ),
                          ),
                          const SizedBox(width: 10),
                          FilledButton.tonal(
                            key: const ValueKey('keyGroupAddText'),
                            onPressed: _addText,
                            child: Text(t.addAction),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (!typing) TerminalKeypad(modifiers: _modifiers, onKey: _add),
          ],
        ),
      ),
    );
  }
}
