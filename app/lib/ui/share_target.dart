import 'package:flutter/material.dart';

import '../files/files_platform.dart';
import '../l10n/app_localizations.dart';
import '../ssh/terminal_session.dart';
import '../theme.dart';
import 'session_tab.dart';

bool _takes(TerminalTab tab, Shared shared) => shared.files.entries.isEmpty
    ? tab.state == SessionState.connected
    : tab.session.isSsh && tab.session.wasConnected && tab.open;

Future<TerminalTab?> askShareTarget(BuildContext context, Shared shared, Iterable<TerminalTab> tabs) async {
  final fitting = [
    for (final tab in tabs)
      if (_takes(tab, shared)) tab,
  ];
  if (fitting.isEmpty) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(AppLocalizations.of(context).shareNoTerminal), persist: false));
    return null;
  }
  return showModalBottomSheet<TerminalTab>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => _TargetSheet(shared: shared, tabs: fitting),
  );
}

class _TargetSheet extends StatelessWidget {
  const _TargetSheet({required this.shared, required this.tabs});

  final Shared shared;
  final List<TerminalTab> tabs;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final names = shared.files.entries.map((entry) => entry.name).join(', ');
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.7),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    t.shareWhichTerminal,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    names.isEmpty ? shared.text!.trim() : names,
                    key: const ValueKey('sharedWhat'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: c.muted, fontSize: 13),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final (i, tab) in tabs.indexed)
                    ListTile(
                      key: ValueKey('shareTo-$i'),
                      leading: TabMark(tab: tab, ring: c.surface, size: 34),
                      title: TabTitle(
                        tab: tab,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: Text(tabStatus(t, tab), style: TextStyle(color: c.muted, fontSize: 13)),
                      onTap: () => Navigator.pop(context, tab),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
