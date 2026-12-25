import 'dart:math' show min;

import 'package:clock/clock.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../files/entry.dart';
import '../files/folder_browser.dart';
import '../l10n/app_localizations.dart';
import '../theme.dart';
import 'file_texts.dart';

class FileDrag {
  const FileDrag(this.from, this.entries);
  final FolderBrowser from;
  final List<RemoteEntry> entries;
}

class FileSelection extends ChangeNotifier {
  final paths = <String>{};
  String? _anchor;
  String? _cursor;
  ({String path, DateTime at})? _lastClick;

  bool contains(RemoteEntry e) => paths.contains(e.path);
  List<RemoteEntry> of(List<RemoteEntry> entries) => entries.where(contains).toList();
  bool get isEmpty => paths.isEmpty;

  void clear() {
    if (paths.isEmpty) return;
    paths.clear();
    notifyListeners();
  }

  void selectAll(List<RemoteEntry> entries) {
    paths.addAll(entries.map((e) => e.path));
    notifyListeners();
  }

  void toggle(RemoteEntry entry) {
    if (!paths.remove(entry.path)) paths.add(entry.path);
    _anchor = _cursor = entry.path;
    notifyListeners();
  }

  void only(RemoteEntry entry) {
    paths
      ..clear()
      ..add(entry.path);
    _anchor = _cursor = entry.path;
    notifyListeners();
  }

  bool _rangeTo(RemoteEntry entry, List<RemoteEntry> entries) {
    final from = entries.indexWhere((e) => e.path == _anchor);
    final to = entries.indexOf(entry);
    if (from < 0 || to < 0) return false;
    final (a, b) = from < to ? (from, to) : (to, from);
    paths
      ..clear()
      ..addAll(entries.sublist(a, b + 1).map((e) => e.path));
    _cursor = entry.path;
    notifyListeners();
    return true;
  }

  void click(RemoteEntry entry, List<RemoteEntry> entries) {
    final keys = HardwareKeyboard.instance;
    if (keys.isShiftPressed && _rangeTo(entry, entries)) return;
    keys.isControlPressed || keys.isMetaPressed ? toggle(entry) : only(entry);
  }

  int? move(int step, List<RemoteEntry> entries, {bool extend = false}) {
    if (entries.isEmpty) return null;
    final at = entries.indexWhere((e) => e.path == _cursor);
    final to = at < 0 ? (step < 0 ? entries.length - 1 : 0) : (at + step).clamp(0, entries.length - 1);
    if (!extend || !_rangeTo(entries[to], entries)) only(entries[to]);
    return to;
  }

  bool isDoubleClick(RemoteEntry entry) {
    final now = clock.now();
    final again = _lastClick?.path == entry.path && now.difference(_lastClick!.at) < const Duration(milliseconds: 400);
    _lastClick = again ? null : (path: entry.path, at: now);
    return again;
  }
}

const _touch = {PointerDeviceKind.touch, PointerDeviceKind.stylus, PointerDeviceKind.invertedStylus};
const _pointer = {PointerDeviceKind.mouse, PointerDeviceKind.trackpad, PointerDeviceKind.unknown};

class _RowDraggable extends Draggable<FileDrag> {
  const _RowDraggable({
    required this.byTouch,
    required FileDrag super.data,
    required super.feedback,
    required super.child,
    super.onDragStarted,
  }) : super(dragAnchorStrategy: pointerDragAnchorStrategy);

  final bool byTouch;

  @override
  MultiDragGestureRecognizer createRecognizer(GestureMultiDragStartCallback onStart) =>
      byTouch
            ? DelayedMultiDragGestureRecognizer(supportedDevices: _touch)
            : ImmediateMultiDragGestureRecognizer(supportedDevices: _pointer)
        ..onStart = onStart;
}

enum _Column {
  size(84, 340),
  modified(150, 500),
  permissions(100, 640),
  owner(120, 780),
  kind(70, 860);

  const _Column(this.width, this.from);
  final double width;

  final double from;
}

class FileTable extends StatefulWidget {
  const FileTable({
    super.key,
    required this.browser,
    required this.selection,
    required this.scroll,
    required this.onSort,
    required this.onOpen,
    required this.onMenu,
    required this.focusNode,
    required this.onKey,
    required this.onDrop,
    required this.onDropPaths,
  });

  final FolderBrowser browser;
  final FileSelection selection;
  final ScrollController scroll;
  final ValueChanged<SortBy> onSort;
  final ValueChanged<RemoteEntry> onOpen;
  final void Function(Offset at, RemoteEntry entry) onMenu;
  final FocusNode focusNode;
  final FocusOnKeyEventCallback onKey;

  final void Function(FileDrag drag, String folder) onDrop;

  final void Function(List<String> paths, String folder) onDropPaths;

  static double rowExtent(BuildContext context) => switch (Theme.of(context).platform) {
    TargetPlatform.android || TargetPlatform.iOS => 48,
    _ => 36,
  };

  @override
  State<FileTable> createState() => _FileTableState();
}

class _FileTableState extends State<FileTable> {
  final _list = GlobalKey();
  var _byTouch = false;

  String? _over;

  List<RemoteEntry> get _entries => widget.browser.entries;
  String get _prefix => widget.browser.store.isLocal ? 'local-' : '';

  String _folderAt(Offset global) {
    final box = _list.currentContext?.findRenderObject() as RenderBox?;
    final here = widget.browser.path!;
    if (box == null || !widget.scroll.hasClients) return here;
    final y = box.globalToLocal(global).dy;
    if (y < 0) return here;
    final row = (y + widget.scroll.offset) ~/ FileTable.rowExtent(context);
    if (row >= _entries.length) return here;
    final entry = _entries[row];
    return entry.isDirectory ? entry.path : here;
  }

  void _hover(String? folder) {
    if (folder != _over) setState(() => _over = folder);
  }

  Widget _header(String label, SortBy? by, {double? width}) {
    final c = context.colors;
    final on = by != null && widget.browser.sortBy == by;
    final ascending = by == SortBy.name || by == SortBy.kind ? !widget.browser.reversed : widget.browser.reversed;
    final cell = Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: on ? c.ink : c.muted, fontWeight: FontWeight.w700, fontSize: 12.5),
            ),
          ),
          if (on) Icon(ascending ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded, size: 14, color: c.ink),
        ],
      ),
    );
    final child = by == null
        ? cell
        : InkWell(
            key: ValueKey('sort-${widget.browser.store.isLocal ? 'local' : 'remote'}-${by.name}'),
            onTap: () => widget.onSort(by),
            child: cell,
          );
    return width == null ? Expanded(child: child) : SizedBox(width: width, child: child);
  }

  Widget _row(RemoteEntry e, List<_Column> columns) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final locale = localeOf(context);
    final selection = widget.selection;
    final start = startOf(context);
    final on = selection.contains(e);
    final muted = TextStyle(color: c.muted, fontSize: 12.5);
    final mono = muted.copyWith(fontFamily: 'JetBrainsMono', fontSize: 12);

    Widget cell(_Column column) {
      final (text, style, ltr) = switch (column) {
        _Column.size => (!e.isDirectory && e.size != null ? formatSize(e.size!, locale) : '', muted, true),
        _Column.modified => (e.modified == null ? '' : formatDate(e.modified!, locale), muted, false),
        _Column.permissions => (e.permissions == null ? '' : permissionString(e.permissions!), mono, true),
        _Column.owner => ([?e.owner, ?e.group].join(':'), mono, true),
        _Column.kind => (e.isDirectory ? '' : e.extension.toUpperCase(), muted, true),
      };
      return SizedBox(
        width: column.width,
        child: Text(
          text,
          textDirection: ltr ? TextDirection.ltr : null,
          textAlign: ltr ? start : null,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: style,
        ),
      );
    }

    void menu(Offset at) {
      widget.focusNode.requestFocus();
      if (!selection.contains(e)) selection.only(e);
      widget.onMenu(at, e);
    }

    final content = Material(
      color: _over == e.path
          ? c.brand.withValues(alpha: 0.24)
          : on
          ? c.brand.withValues(alpha: 0.14)
          : Colors.transparent,
      child: InkWell(
        key: ValueKey('${_prefix}row-${e.name}'),
        canRequestFocus: false,
        hoverColor: c.brand.withValues(alpha: 0.06),
        onTapDown: (details) => _byTouch = _touch.contains(details.kind),
        onTap: () {
          widget.focusNode.requestFocus();
          if (_byTouch) {
            selection.isEmpty ? widget.onOpen(e) : selection.toggle(e);
          } else {
            selection.isDoubleClick(e) ? widget.onOpen(e) : selection.click(e, _entries);
          }
        },
        onSecondaryTapUp: (d) => menu(d.globalPosition),
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: 16),
          child: Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Icon(
                      e.isDirectory ? Icons.folder_rounded : Icons.insert_drive_file_outlined,
                      size: 18,
                      color: e.isDirectory ? c.brand : c.muted,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        e.name,
                        textDirection: TextDirection.ltr,
                        textAlign: start,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: e.isDirectory ? FontWeight.w600 : FontWeight.w400,
                          color: e.isHidden ? c.muted : c.ink,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                ),
              ),
              for (final column in columns) cell(column),
              Builder(
                builder: (button) => IconButton(
                  key: ValueKey('${_prefix}rowMenu-${e.name}'),
                  tooltip: t.moreActions,
                  visualDensity: VisualDensity.compact,
                  constraints: const BoxConstraints.tightFor(width: _menuWidth, height: _menuWidth),
                  padding: EdgeInsets.zero,
                  color: c.muted,
                  icon: const Icon(Icons.more_vert_rounded, size: 18),
                  onPressed: () {
                    final box = button.findRenderObject()! as RenderBox;
                    menu(box.localToGlobal(box.size.bottomLeft(Offset.zero)));
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );

    final dragged = on ? selection.of(_entries) : [e];
    final drag = FileDrag(widget.browser, dragged);
    final feedback = Material(
      color: c.brand,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Text(
          dragged.length == 1 ? dragged.single.name : t.selectedCount(dragged.length),
          style: TextStyle(color: c.brandContrast, fontWeight: FontWeight.w600),
        ),
      ),
    );
    return _RowDraggable(
      byTouch: true,
      data: drag,
      feedback: feedback,
      onDragStarted: () {
        HapticFeedback.selectionClick();
        if (!selection.contains(e)) selection.toggle(e);
      },
      child: _RowDraggable(byTouch: false, data: drag, feedback: feedback, child: content),
    );
  }

  static const _menuWidth = 36.0;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final browser = widget.browser;
    final extent = FileTable.rowExtent(context);

    final table = LayoutBuilder(
      builder: (context, box) {
        final columns = [
          for (final column in _Column.values)
            if (box.maxWidth >= column.from &&
                (!browser.store.isLocal || (column != _Column.permissions && column != _Column.owner)))
              column,
        ];
        return Column(
          children: [
            Container(
              padding: const EdgeInsetsDirectional.only(start: 16, end: _menuWidth),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: c.line)),
              ),
              child: Row(
                children: [
                  _header(t.columnName, SortBy.name),
                  for (final column in columns)
                    _header(
                      switch (column) {
                        _Column.size => t.columnSize,
                        _Column.modified => t.columnModified,
                        _Column.permissions => t.permissionsTitle,
                        _Column.owner => t.permissionOwner,
                        _Column.kind => t.columnKind,
                      },
                      switch (column) {
                        _Column.size => SortBy.size,
                        _Column.modified => SortBy.modified,
                        _Column.kind => SortBy.kind,
                        _ => null,
                      },
                      width: column.width,
                    ),
                ],
              ),
            ),
            Expanded(
              child: Focus(
                focusNode: widget.focusNode,
                onKeyEvent: widget.onKey,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    widget.focusNode.requestFocus();
                    widget.selection.clear();
                  },
                  child: browser.entries.isEmpty
                      ? Center(
                          child: Text(
                            browser.loading
                                ? ''
                                : browser.filter.isEmpty
                                ? t.folderEmpty
                                : t.nothingMatches,
                            style: TextStyle(color: c.muted),
                          ),
                        )
                      : ListenableBuilder(
                          key: _list,
                          listenable: widget.selection,
                          builder: (context, _) => Scrollbar(
                            controller: widget.scroll,
                            child: ListView.builder(
                              key: ValueKey('filesTable-${browser.store.isLocal ? 'local' : 'remote'}'),
                              controller: widget.scroll,
                              itemCount: browser.entries.length,
                              itemExtent: extent,
                              itemBuilder: (context, i) => _row(browser.entries[i], columns),
                            ),
                          ),
                        ),
                ),
              ),
            ),
          ],
        );
      },
    );

    final takesFiles =
        Theme.of(context).platform != TargetPlatform.android &&
        Visibility.of(context) &&
        (ModalRoute.of(context)?.isCurrent ?? true);
    return DropTarget(
      enable: takesFiles,
      onDragUpdated: (d) => _hover(_folderAt(d.globalPosition)),
      onDragExited: (_) => _hover(null),
      onDragDone: (d) {
        final folder = _folderAt(d.globalPosition);
        _hover(null);
        widget.onDropPaths([for (final file in d.files) file.path], folder);
      },
      child: DragTarget<FileDrag>(
        onWillAcceptWithDetails: (d) => !identical(d.data.from, browser),
        onMove: (d) => identical(d.data.from, browser) ? null : _hover(_folderAt(d.offset)),
        onLeave: (_) => _hover(null),
        onAcceptWithDetails: (d) {
          final folder = _folderAt(d.offset);
          _hover(null);
          widget.onDrop(d.data, folder);
        },
        builder: (context, _, _) => DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            border: _over == null ? null : Border.all(color: c.brand, width: 2),
            color: _over == browser.path ? c.brand.withValues(alpha: 0.05) : null,
          ),
          child: table,
        ),
      ),
    );
  }
}

void showRow(ScrollController scroll, int row, double extent) {
  if (!scroll.hasClients) return;
  final position = scroll.position;
  final top = row * extent;
  if (top < position.pixels) {
    scroll.jumpTo(top);
  } else if (top + extent > position.pixels + position.viewportDimension) {
    scroll.jumpTo(min(top + extent - position.viewportDimension, position.maxScrollExtent));
  }
}
