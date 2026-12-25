import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../terminal/key_bar_layout.dart';
import '../terminal/sticky_modifiers.dart';
import '../theme.dart';
import 'terminal_key_bar.dart';

class KeyChoiceField extends StatelessWidget {
  const KeyChoiceField({
    super.key,
    required this.label,
    required this.value,
    required this.offLabel,
    required this.onChanged,
  });

  final String label;
  final BarKey? value;
  final String offLabel;
  final ValueChanged<String> onChanged;

  Future<void> _choose(BuildContext context) async {
    final chosen = await Navigator.of(context).push(
      MaterialPageRoute<String>(
        fullscreenDialog: true,
        builder: (_) => _KeyChooserPage(title: label, value: value, offLabel: offLabel),
      ),
    );
    if (chosen != null) onChanged(chosen);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final key = value;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => _choose(context),
      child: InputDecorator(
        decoration: InputDecoration(labelText: label, suffixIcon: const Icon(Icons.chevron_right_rounded)),
        child: switch (key) {
          null => Text(offLabel, style: TextStyle(color: c.muted)),
          BarKey(:final action?) => Row(
            children: [
              Icon(keyActionIcon(action), size: 18, color: c.brand),
              const SizedBox(width: 8),
              Flexible(child: Text(keyActionName(t, action), overflow: TextOverflow.ellipsis)),
            ],
          ),
          _ => Text(
            key.label,
            textDirection: TextDirection.ltr,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontFamily: 'JetBrainsMono', fontWeight: FontWeight.w700),
          ),
        },
      ),
    );
  }
}

class _KeyChooserPage extends StatefulWidget {
  const _KeyChooserPage({required this.title, required this.value, required this.offLabel});

  final String title;
  final BarKey? value;
  final String offLabel;

  @override
  State<_KeyChooserPage> createState() => _KeyChooserPageState();
}

class _KeyChooserPageState extends State<_KeyChooserPage> {
  late final _text = TextEditingController(text: _typesText ? widget.value!.text : '');
  final _modifiers = StickyModifiers();

  bool get _typesText => widget.value?.id.startsWith('text:') ?? false;

  @override
  void dispose() {
    _text.dispose();
    _modifiers.dispose();
    super.dispose();
  }

  void _choose(String id) => Navigator.pop(context, id);

  void _chooseText() {
    if (_text.text.isNotEmpty) _choose(BarKey.typing(_text.text).id);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final typing = MediaQuery.viewInsetsOf(context).bottom > 0;
    Widget choice(String key, IconData icon, String name, String id) => ChoiceChip(
      key: ValueKey('choose-$key'),
      showCheckmark: false,
      avatar: Icon(icon, size: 18),
      label: Text(name),
      selected: id == (widget.value?.id ?? ''),
      onSelected: (_) => _choose(id),
    );
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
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
                      Text(t.chooseKeyHelp, style: TextStyle(color: c.muted, fontSize: 13)),
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          choice('off', Icons.block_rounded, widget.offLabel, ''),
                          for (final action in KeyAction.values)
                            choice(
                              action.name,
                              keyActionIcon(action),
                              keyActionName(t, action),
                              'action:${action.name}',
                            ),
                        ],
                      ),
                      const SizedBox(height: 20),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              key: const ValueKey('chooseText'),
                              controller: _text,
                              autocorrect: false,
                              textDirection: TextDirection.ltr,
                              style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 14),
                              onSubmitted: (_) => _chooseText(),
                              decoration: InputDecoration(labelText: t.keyGroupText),
                            ),
                          ),
                          const SizedBox(width: 10),
                          FilledButton.tonal(
                            key: const ValueKey('chooseTextDone'),
                            onPressed: _chooseText,
                            child: Text(t.done),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (!typing) TerminalKeypad(modifiers: _modifiers, onKey: (key) => _choose(key.id)),
          ],
        ),
      ),
    );
  }
}
