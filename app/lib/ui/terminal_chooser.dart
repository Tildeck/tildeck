import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import 'session_tab.dart';

Future<List<TerminalTab>?> chooseTerminals(
  BuildContext context, {
  required String title,
  required List<TerminalTab> tabs,
  required Set<TerminalTab> ticked,
  required String Function(int count) action,
  int least = 1,
}) => showDialog<List<TerminalTab>>(
  context: context,
  builder: (_) => _TerminalChooser(title: title, tabs: tabs, ticked: ticked, action: action, least: least),
);

class _TerminalChooser extends StatefulWidget {
  const _TerminalChooser({
    required this.title,
    required this.tabs,
    required this.ticked,
    required this.action,
    required this.least,
  });

  final String title;
  final List<TerminalTab> tabs;
  final Set<TerminalTab> ticked;
  final String Function(int count) action;
  final int least;

  @override
  State<_TerminalChooser> createState() => _TerminalChooserState();
}

class _TerminalChooserState extends State<_TerminalChooser> {
  late final _chosen = {
    for (final tab in widget.tabs)
      if (widget.ticked.contains(tab)) tab,
  };

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final all = _chosen.length == widget.tabs.length;
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CheckboxListTile(
              key: const ValueKey('chooseAllTerminals'),
              controlAffinity: ListTileControlAffinity.leading,
              contentPadding: EdgeInsets.zero,
              tristate: true,
              value: all ? true : (_chosen.isEmpty ? false : null),
              onChanged: (_) => setState(() => all ? _chosen.clear() : _chosen.addAll(widget.tabs)),
              title: Text(
                t.selectAll,
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: context.shape.text(14.5)),
              ),
            ),
            Divider(height: 1, color: c.line),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final (i, tab) in widget.tabs.indexed)
                    CheckboxListTile(
                      key: ValueKey('chooseTerminal-$i'),
                      controlAffinity: ListTileControlAffinity.leading,
                      contentPadding: EdgeInsets.zero,
                      value: _chosen.contains(tab),
                      onChanged: (on) => setState(() => on == true ? _chosen.add(tab) : _chosen.remove(tab)),
                      secondary: TabMark(tab: tab, ring: c.surface, size: 26),
                      title: TabLabel(
                        tab: tab,
                        style: TextStyle(fontSize: context.shape.text(14.5), color: c.ink),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(
          key: const ValueKey('useChosenTerminals'),
          onPressed: _chosen.length < widget.least
              ? null
              : () => Navigator.pop(context, [
                  for (final tab in widget.tabs)
                    if (_chosen.contains(tab)) tab,
                ]),
          child: Text(widget.action(_chosen.length)),
        ),
      ],
    );
  }
}
