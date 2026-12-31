import 'dart:ui' show SemanticsRole;

import 'package:flutter/material.dart';

import '../theme.dart';
import 'desktop_sidebar.dart' show isDesktopLayout;
import 'grouped_list.dart';

class ActionMenuButton<T> extends PopupMenuButton<T> {
  const ActionMenuButton({
    super.key,
    required super.itemBuilder,
    super.onSelected,
    super.tooltip,
    super.enabled,
    super.child,
    Widget? icon,
    super.iconSize,
    super.iconColor,
    super.padding,
    super.position,
    super.borderRadius,
    super.style,
    this.about,
  }) : super(icon: child == null ? icon ?? const _MoreIcon() : null);

  final Widget? about;

  @override
  PopupMenuButtonState<T> createState() => _ActionMenuButtonState<T>();
}

class _ActionMenuButtonState<T> extends PopupMenuButtonState<T> {
  @override
  Future<void> showButtonMenu() async {
    if (isDesktopLayout(context)) return super.showButtonMenu();
    final entries = widget.itemBuilder(context);
    if (entries.isEmpty) return;
    final chosen = await showActionSheet<T>(context, entries, about: (widget as ActionMenuButton<T>).about);
    if (chosen != null && mounted) widget.onSelected?.call(chosen);
  }
}

class _MoreIcon extends StatelessWidget {
  const _MoreIcon();

  @override
  Widget build(BuildContext context) => Icon(isDesktopLayout(context) ? Icons.adaptive.more : Icons.more_horiz_rounded);
}

class MenuLabel extends StatelessWidget {
  const MenuLabel(this.icon, this.label, {super.key, this.danger = false});

  const MenuLabel.delete(this.label, {super.key}) : icon = Icons.delete_outline_rounded, danger = true;

  final IconData icon;
  final String label;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    if (isDesktopLayout(context)) return Text(label);
    final c = context.colors;
    final enabled = context.findAncestorWidgetOfExactType<_EnabledEntry>()?.enabled ?? true;
    return Row(
      children: [
        Icon(
          icon,
          size: 22,
          color: !enabled
              ? c.muted.withValues(alpha: 0.5)
              : danger
              ? c.danger
              : c.brand,
        ),
        const SizedBox(width: 14),
        Flexible(
          child: Text(label, style: danger && enabled ? TextStyle(color: c.danger) : null),
        ),
      ],
    );
  }
}

class _EnabledEntry extends StatelessWidget {
  const _EnabledEntry({required this.enabled, required this.child});

  final bool enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

Future<T?> showActionSheet<T>(BuildContext context, List<PopupMenuEntry<T>> entries, {Widget? about}) =>
    showModalBottomSheet<T>(
      context: Navigator.of(context).context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheet) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(sheet).bottom),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Semantics(
              role: SemanticsRole.menu,
              explicitChildNodes: true,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 12,
                children: [
                  ?about,
                  for (final group in _groupsOf(entries))
                    GroupedList(
                      indent: 48,
                      children: [
                        for (final entry in group)
                          _EnabledEntry(enabled: entry is! PopupMenuItem<T> || entry.enabled, child: entry),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

List<List<PopupMenuEntry<T>>> _groupsOf<T>(List<PopupMenuEntry<T>> entries) {
  final groups = [<PopupMenuEntry<T>>[]];
  for (final entry in entries) {
    entry is PopupMenuDivider ? groups.add([]) : groups.last.add(entry);
  }
  return groups.where((group) => group.isNotEmpty).toList();
}
