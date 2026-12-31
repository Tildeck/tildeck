import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import 'action_menu.dart';
import 'desktop_sidebar.dart' show isDesktopLayout;

bool get draggingWithMouse =>
    !kIsWeb &&
    const {TargetPlatform.windows, TargetPlatform.linux, TargetPlatform.macOS}.contains(defaultTargetPlatform);

class DoubleClick {
  ({String id, DateTime at})? _last;

  bool completes(String id) {
    final now = clock.now();
    final again = _last?.id == id && now.difference(_last!.at) < const Duration(milliseconds: 400);
    _last = again ? null : (id: id, at: now);
    return again;
  }
}

mixin ItemSelection<W extends StatefulWidget> on State<W> {
  var selected = const <String>{};
  var _lost = const <String>{};
  String? _anchor;

  bool get selectsWithKeyboard => isDesktopLayout(context);
  List<String> get shownIds;
  void deleteSelected();

  bool get selecting => selected.isNotEmpty;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  bool get _onTop => mounted && Visibility.of(context) && (ModalRoute.of(context)?.isCurrent ?? true);

  static bool get _typing =>
      FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<EditableText>() != null;

  bool _onKey(KeyEvent event) {
    if (event is! KeyDownEvent || !_onTop || !selectsWithKeyboard || _typing) return false;
    if (const SingleActivator(LogicalKeyboardKey.keyA, control: true).accepts(event, HardwareKeyboard.instance)) {
      selectAll();
      return true;
    }
    if (_lost.isNotEmpty &&
        const SingleActivator(LogicalKeyboardKey.keyZ, alt: true).accepts(event, HardwareKeyboard.instance)) {
      select(_lost);
      return true;
    }
    if (!selecting) return false;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      clearSelection();
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.delete) {
      deleteSelected();
      return true;
    }
    return false;
  }

  void select(Iterable<String> ids) => setState(() {
    final next = ids.toSet();
    if (next.length <= 1 && selected.length > 1) _lost = selected;
    selected = next;
  });

  void selectAll() => select(shownIds);

  void clearSelection() => select(const []);

  void selectOnly(String id) {
    FocusManager.instance.primaryFocus?.unfocus();
    _anchor = id;
    select([id]);
  }

  void toggleSelected(String id) {
    FocusManager.instance.primaryFocus?.unfocus();
    _anchor = id;
    select(selected.contains(id) ? selected.where((other) => other != id) : [...selected, id]);
  }

  void _selectUpTo(String id) {
    FocusManager.instance.primaryFocus?.unfocus();
    final ids = shownIds;
    final from = _anchor == null ? -1 : ids.indexOf(_anchor!), to = ids.indexOf(id);
    if (from < 0 || to < 0) return toggleSelected(id);
    select([...selected, ...ids.sublist(from < to ? from : to, (from < to ? to : from) + 1)]);
  }

  bool tapSelects(String id, {bool addsToSelection = true}) {
    final keys = HardwareKeyboard.instance;
    if (selectsWithKeyboard && keys.isShiftPressed) {
      _selectUpTo(id);
    } else if (selecting && addsToSelection || selectsWithKeyboard && (keys.isControlPressed || keys.isMetaPressed)) {
      toggleSelected(id);
    } else {
      return false;
    }
    return true;
  }

  void forgetMissing(bool Function(String id) exists) => selected = {...selected.where(exists)};

  Widget endsSelectionFirst(Widget child) => PopScope(
    canPop: !selecting || !Visibility.of(context),
    onPopInvokedWithResult: (popped, _) {
      if (!popped && selecting) clearSelection();
    },
    child: child,
  );

  AppBar selectionAppBar(List<SelectionAction> actions) => AppBar(
    automaticallyImplyLeading: false,
    titleSpacing: isDesktopLayout(context) ? 16 : 4,
    title: DefaultTextStyle.merge(
      style: Theme.of(context).textTheme.bodyLarge,
      child: LayoutBuilder(
        builder: (context, box) => SelectionBar(
          count: selected.length,
          onClear: clearSelection,
          iconsOnly: box.maxWidth < 640,
          actions: [
            SelectionAction('selectAll', Icons.select_all_rounded, AppLocalizations.of(context).selectAll, selectAll),
            ...actions,
          ],
        ),
      ),
    ),
  );
}

class SelectionAction {
  const SelectionAction(this.id, this.icon, this.label, this.run, {this.danger = false});

  final String id;
  final IconData icon;
  final String label;
  final VoidCallback run;
  final bool danger;
}

class SelectionBar extends StatelessWidget {
  const SelectionBar({
    super.key,
    required this.count,
    required this.onClear,
    required this.iconsOnly,
    required this.actions,
    this.more = const [],
  });

  final int count;
  final VoidCallback onClear;
  final bool iconsOnly;
  final List<SelectionAction> actions;
  final List<SelectionAction> more;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    Color? colorOf(SelectionAction action) => action.danger ? c.danger : null;
    return Row(
      key: const ValueKey('selectionBar'),
      children: [
        IconButton(
          key: const ValueKey('clearSelection'),
          tooltip: t.clearSelection,
          icon: Icon(Icons.close_rounded, size: 20, color: c.muted),
          onPressed: onClear,
        ),
        Expanded(
          child: Text(
            t.selectedCount(count),
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
        for (final action in actions)
          iconsOnly
              ? IconButton(
                  key: ValueKey(action.id),
                  tooltip: action.label,
                  icon: Icon(action.icon, size: 21, color: colorOf(action) ?? c.brand),
                  onPressed: action.run,
                )
              : TextButton.icon(
                  key: ValueKey(action.id),
                  style: TextButton.styleFrom(foregroundColor: colorOf(action) ?? c.brand),
                  icon: Icon(action.icon, size: 18),
                  label: Text(action.label),
                  onPressed: action.run,
                ),
        if (more.isNotEmpty)
          ActionMenuButton<VoidCallback>(
            key: const ValueKey('moreSelected'),
            tooltip: t.moreActions,
            onSelected: (run) => run(),
            itemBuilder: (_) => [
              for (final action in more)
                PopupMenuItem(
                  key: ValueKey(action.id),
                  value: action.run,
                  child: isDesktopLayout(context)
                      ? Text(action.label, style: TextStyle(color: colorOf(action)))
                      : MenuLabel(action.icon, action.label, danger: action.danger),
                ),
            ],
          ),
      ],
    );
  }
}
