import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import 'app_commands.dart';
import 'fuzzy_match.dart';

enum PaletteTarget { server, command, snippet }

class PaletteItem {
  const PaletteItem({
    required this.icon,
    required this.title,
    required this.kind,
    this.detail,
    this.keys,
    this.target = PaletteTarget.command,
    required this.run,
  });

  final IconData icon;
  final String title;
  final String kind;
  final String? detail;
  final String? keys;
  final PaletteTarget target;
  final VoidCallback run;

  int? score(String query) =>
      matchScore(query, title: title, detail: detail ?? '', kind: kind, loosely: target != PaletteTarget.snippet);
}

List<PaletteItem> ranked(List<PaletteItem> items, String query, {PaletteItem? typedAddress}) {
  final found = [
    for (final (order, item) in items.indexed)
      if (item.score(query) case final score?) (item: item, score: score, order: order),
  ]..sort((a, b) => a.score == b.score ? a.order - b.order : b.score - a.score);
  if (typedAddress == null) return [for (final match in found) match.item];
  bool isSavedServer(({PaletteItem item, int score, int order}) match) =>
      match.item.target == PaletteTarget.server && match.score >= firmMatch;
  final servers = [for (final match in found.where(isSavedServer)) match.item];
  return [
    if (typedAddress.target == PaletteTarget.server) ...[typedAddress, ...servers] else ...[...servers, typedAddress],
    for (final match in found)
      if (!isSavedServer(match)) match.item,
  ];
}

Future<void> showCommandPalette(
  BuildContext context,
  List<PaletteItem> items, {
  PaletteItem? Function(String query)? quick,
  String? hint,
  String? empty,
}) async {
  final chosen = await showDialog<PaletteItem>(
    context: context,
    builder: (_) => _CommandPalette(items: items, quick: quick, hint: hint, empty: empty),
  );
  chosen?.run();
}

class _CommandPalette extends StatefulWidget {
  const _CommandPalette({required this.items, this.quick, this.hint, this.empty});

  final List<PaletteItem> items;
  final PaletteItem? Function(String query)? quick;
  final String? hint;
  final String? empty;

  @override
  State<_CommandPalette> createState() => _CommandPaletteState();
}

class _CommandPaletteState extends State<_CommandPalette> {
  final _query = TextEditingController();
  final _scroll = ScrollController();
  late List<PaletteItem> _shown = _find('');
  int _current = 0;

  static const _maxShown = 50;
  static const _rowHeight = 52.0;
  static const _listPadding = 6.0;

  @override
  void dispose() {
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  List<PaletteItem> _find(String query) =>
      ranked(widget.items, query, typedAddress: widget.quick?.call(query)).take(_maxShown).toList();

  void _search(String query) {
    setState(() {
      _shown = _find(query);
      _current = 0;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _step(int by) {
    if (_shown.isEmpty) return;
    setState(() => _current = (_current + by) % _shown.length);
    final position = _scroll.position;
    final top = _current * _rowHeight;
    final bottom = top + _rowHeight + 2 * _listPadding;
    if (position.pixels > top) return _scroll.jumpTo(top);
    if (position.pixels + position.viewportDimension < bottom) _scroll.jumpTo(bottom - position.viewportDimension);
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        _step(1);
      case LogicalKeyboardKey.arrowUp:
        _step(-1);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  void _choose() {
    if (_shown.isNotEmpty) Navigator.pop(context, _shown[_current]);
  }

  Widget _row(int i) {
    final c = context.colors;
    final item = _shown[i];
    return ListTile(
      key: ValueKey('paletteItem-$i'),
      dense: true,
      minTileHeight: _rowHeight,
      minVerticalPadding: 0,
      selected: i == _current,
      selectedTileColor: c.brand.withValues(alpha: 0.14),
      selectedColor: c.ink,
      leading: Icon(item.icon, size: 20, color: c.brand),
      title: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            item.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w600, height: 1.3),
          ),
          if (item.detail case final detail?)
            Text(
              detail,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: c.muted, fontSize: 12, height: 1.3),
            ),
        ],
      ),
      trailing: item.keys == null
          ? Text(item.kind, style: TextStyle(color: c.muted, fontSize: 12))
          : KeyLabel(item.keys!),
      onTap: () => Navigator.pop(context, item),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return Dialog(
      alignment: Alignment.topCenter,
      insetPadding: const EdgeInsets.fromLTRB(16, 72, 16, 24),
      child: SizedBox(
        width: 620,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: Focus(
                onKeyEvent: _onKey,
                child: TextField(
                  key: const ValueKey('paletteQuery'),
                  controller: _query,
                  autofocus: true,
                  onChanged: _search,
                  onSubmitted: (_) => _choose(),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search_rounded),
                    hintText: widget.hint ?? t.paletteHint,
                    isDense: true,
                  ),
                ),
              ),
            ),
            Divider(height: 1, color: c.line),
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 440),
                child: _shown.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          widget.items.isEmpty ? widget.empty ?? t.paletteNoMatch : t.paletteNoMatch,
                          textAlign: TextAlign.center,
                          style: TextStyle(color: c.muted),
                        ),
                      )
                    : ListView.builder(
                        controller: _scroll,
                        shrinkWrap: true,
                        padding: const EdgeInsets.symmetric(vertical: _listPadding),
                        itemExtent: _rowHeight,
                        itemCount: _shown.length,
                        itemBuilder: (context, i) => _row(i),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
