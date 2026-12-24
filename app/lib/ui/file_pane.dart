import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../files/opened_copy.dart';
import '../l10n/app_localizations.dart';
import '../local/local_browser.dart';
import '../ssh/file_browser.dart';
import '../theme.dart';
import 'deletion_bar.dart';
import 'file_actions.dart';
import 'file_problem.dart';
import 'file_table.dart';
import 'file_texts.dart';

class FilePane extends StatefulWidget {
  const FilePane({
    super.key,
    required this.side,
    required this.other,
    required this.isFirst,
    required this.actions,
    required this.focusNode,
    required this.sources,
    required this.onSwitch,
  });

  final FilesSide side;

  final FilesSide? other;
  final bool isFirst;
  final FileActions actions;
  final FocusNode focusNode;

  final List<({String id, String label, IconData icon, VoidCallback run})> Function() sources;

  final VoidCallback? onSwitch;

  @override
  State<FilePane> createState() => _FilePaneState();
}

class _FilePaneState extends State<FilePane> {
  final _selection = FileSelection();
  final _scroll = ScrollController();
  final _filter = TextEditingController();
  final _filterFocus = FocusNode(debugLabel: 'filesFilter');
  final _path = TextEditingController();
  final _pathFocus = FocusNode(debugLabel: 'filesPath');
  var _filtering = false;
  var _typingPath = false;
  String? _shown;

  FolderBrowser get _browser => widget.side.browser;
  FileActions get _do => widget.actions;
  bool get _local => _browser.store.isLocal;
  String get _key => _local ? 'local' : 'files';

  @override
  void initState() {
    super.initState();
    _browser.addListener(_follow);
    _shown = _browser.path;
    _pathFocus.addListener(_leavePath);
  }

  @override
  void dispose() {
    _browser.removeListener(_follow);
    _pathFocus.removeListener(_leavePath);
    _selection.dispose();
    _scroll.dispose();
    _filter.dispose();
    _filterFocus.dispose();
    _path.dispose();
    _pathFocus.dispose();
    super.dispose();
  }

  void _follow() {
    final path = _browser.path;
    if (path == _shown) return;
    final from = _shown;
    _shown = path;
    _selection.clear();
    _filter.clear();
    _filtering = false;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    final cameFrom = _browser.entries.where((e) => e.path == from).firstOrNull;
    if (cameFrom == null) return;
    _selection.only(cameFrom);
    WidgetsBinding.instance.addPostFrameCallback((_) => _show(_browser.entries.indexOf(cameFrom)));
  }

  void _show(int? row) {
    if (row != null && row >= 0 && mounted) showRow(_scroll, row, FileTable.rowExtent(context));
  }

  void _startFilter([String typed = '']) {
    _filter.value = TextEditingValue(
      text: typed,
      selection: TextSelection.collapsed(offset: typed.length),
    );
    _browser.setFilter(typed);
    setState(() => _filtering = true);
    WidgetsBinding.instance.addPostFrameCallback((_) => _filterFocus.requestFocus());
  }

  void _endFilter() {
    _browser.setFilter('');
    setState(() => _filtering = false);
    widget.focusNode.requestFocus();
  }

  void _typePath() {
    _path.value = TextEditingValue(
      text: _browser.path ?? '',
      selection: TextSelection(baseOffset: 0, extentOffset: _browser.path?.length ?? 0),
    );
    setState(() => _typingPath = true);
    WidgetsBinding.instance.addPostFrameCallback((_) => _pathFocus.requestFocus());
  }

  void _leavePath() {
    if (!_pathFocus.hasFocus && _typingPath) setState(() => _typingPath = false);
  }

  Future<void> _goTo(String typed) async {
    setState(() => _typingPath = false);
    widget.focusNode.requestFocus();
    if (typed.trim().isNotEmpty) await _browser.goTo(typed);
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    final control = keys.isControlPressed || keys.isMetaPressed;
    final entries = _browser.entries;
    final chosen = _selection.of(entries);
    final one = chosen.length == 1 ? chosen.single : null;
    final page = _scroll.hasClients ? _scroll.position.viewportDimension ~/ FileTable.rowExtent(context) - 1 : 10;
    void move(int step) => _show(_selection.move(step, entries, extend: keys.isShiftPressed));

    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        move(1);
      case LogicalKeyboardKey.arrowUp:
        move(-1);
      case LogicalKeyboardKey.pageDown:
        move(page);
      case LogicalKeyboardKey.pageUp:
        move(-page);
      case LogicalKeyboardKey.home:
        move(-entries.length);
      case LogicalKeyboardKey.end:
        move(entries.length);
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter when one != null:
        _do.open(widget.side, one);
      case LogicalKeyboardKey.backspace:
        _browser.up();
      case LogicalKeyboardKey.delete when chosen.isNotEmpty:
        _do.delete(_browser, chosen);
      case LogicalKeyboardKey.f2 when one != null:
        _do.rename(_browser, one);
      case LogicalKeyboardKey.f5:
        _browser.refresh();
      case LogicalKeyboardKey.tab when widget.onSwitch != null && !control:
        widget.onSwitch!();
      case LogicalKeyboardKey.keyA when control && !keys.isShiftPressed:
        _selection.selectAll(entries);
      case LogicalKeyboardKey.keyF when control && !keys.isShiftPressed:
        _startFilter();
      case LogicalKeyboardKey.keyL when control && !keys.isShiftPressed:
        _typePath();
      case LogicalKeyboardKey.escape when _filtering:
        _endFilter();
      case LogicalKeyboardKey.escape when !_selection.isEmpty:
        _selection.clear();
      default:
        final typed = event.character;
        if (control || keys.isAltPressed || typed == null || typed.trim().isEmpty || typed.codeUnitAt(0) < 0x20) {
          return KeyEventResult.ignored;
        }
        _startFilter(typed);
    }
    return KeyEventResult.handled;
  }

  Future<void> _menu(Offset at, RemoteEntry _) async {
    final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
    final action = await showMenu<FileAction>(
      context: context,
      position: RelativeRect.fromRect(at & const Size(1, 1), Offset.zero & overlay.size),
      items: actionItems(_do.about(widget.side, _selection.of(_browser.entries), other: widget.other)),
    );
    if (action != null && mounted) await action.run();
  }

  Widget _button(String id, String tooltip, IconData icon, VoidCallback? onPressed, {bool? on, IconData? onIcon}) =>
      IconButton(
        key: ValueKey('$_key$id'),
        tooltip: tooltip,
        visualDensity: VisualDensity.compact,
        iconSize: 19,
        isSelected: on,
        onPressed: onPressed,
        icon: Icon(icon),
        selectedIcon: onIcon == null ? null : Icon(onIcon),
      );

  Widget _source(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return MenuAnchor(
      menuChildren: [
        for (final source in widget.sources())
          MenuItemButton(
            key: ValueKey('source-${source.id}'),
            leadingIcon: Icon(source.icon, size: 18),
            onPressed: source.run,
            child: Text(source.label),
          ),
      ],
      builder: (context, menu, _) => Tooltip(
        message: t.changeSide,
        child: TextButton(
          key: ValueKey('${_key}Source'),
          style: TextButton.styleFrom(
            foregroundColor: c.ink,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            minimumSize: const Size(0, 34),
          ),
          onPressed: () => menu.isOpen ? menu.close() : menu.open(),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(_local ? Icons.computer_outlined : Icons.dns_outlined, size: 18, color: c.brand),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  _local ? t.thisComputer : widget.side.title,
                  textDirection: _local ? null : TextDirection.ltr,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              Icon(Icons.arrow_drop_down_rounded, size: 20, color: c.muted),
            ],
          ),
        ),
      ),
    );
  }

  Widget _view(BuildContext context) {
    final t = AppLocalizations.of(context);
    return MenuAnchor(
      menuChildren: [
        CheckboxMenuButton(
          key: ValueKey('${_key}ShowHidden'),
          value: _browser.showHidden,
          onChanged: (_) => _browser.setShowHidden(!_browser.showHidden),
          child: Text(t.showHiddenFiles),
        ),
        MenuItemButton(
          key: ValueKey('${_key}SelectAll'),
          leadingIcon: const Icon(Icons.select_all_rounded, size: 18),
          onPressed: () => _selection.selectAll(_browser.entries),
          child: Text(t.selectAll),
        ),
        const Divider(height: 9),
        for (final (by, label) in sortLabels(t))
          MenuItemButton(
            key: ValueKey('${_key}Sort-${by.name}'),
            closeOnActivate: false,
            leadingIcon: Icon(
              _browser.sortBy != by
                  ? null
                  : _browser.reversed
                  ? Icons.arrow_upward_rounded
                  : Icons.arrow_downward_rounded,
              size: 18,
            ),
            onPressed: () => _browser.setSortBy(by),
            child: Text(label),
          ),
      ],
      builder: (context, menu, _) =>
          _button('View', t.viewOptions, Icons.tune_rounded, () => menu.isOpen ? menu.close() : menu.open()),
    );
  }

  Widget _upload(BuildContext context) {
    final t = AppLocalizations.of(context);
    return MenuAnchor(
      menuChildren: [
        MenuItemButton(
          key: const ValueKey('filesUploadFiles'),
          leadingIcon: const Icon(Icons.upload_file_outlined, size: 18),
          onPressed: () => _do.upload(widget.side),
          child: Text(t.uploadFiles),
        ),
        MenuItemButton(
          key: const ValueKey('filesUploadFolder'),
          leadingIcon: const Icon(Icons.drive_folder_upload_outlined, size: 18),
          onPressed: () => _do.upload(widget.side, folder: true),
          child: Text(t.uploadFolder),
        ),
      ],
      builder: (context, menu, _) => _button(
        'Upload',
        t.upload,
        Icons.upload_rounded,
        _browser.path == null ? null : () => menu.isOpen ? menu.close() : menu.open(),
      ),
    );
  }

  Widget _filterField(BuildContext context) {
    final t = AppLocalizations.of(context);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): _endFilter,
        const SingleActivator(LogicalKeyboardKey.arrowDown): () {
          widget.focusNode.requestFocus();
          _show(_selection.move(1, _browser.entries));
        },
      },
      child: SizedBox(
        height: 34,
        child: TextField(
          key: ValueKey('${_key}Filter'),
          controller: _filter,
          focusNode: _filterFocus,
          onChanged: _browser.setFilter,
          onSubmitted: (_) {
            widget.focusNode.requestFocus();
            if (_browser.entries.isNotEmpty) _selection.only(_browser.entries.first);
          },
          decoration: InputDecoration(
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            hintText: t.filterHint,
            prefixIcon: const Icon(Icons.search_rounded, size: 18),
            prefixIconConstraints: const BoxConstraints(minWidth: 34),
            suffixIcon: IconButton(
              tooltip: t.cancel,
              iconSize: 16,
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              onPressed: _endFilter,
              icon: const Icon(Icons.close_rounded),
            ),
            suffixIconConstraints: const BoxConstraints(minWidth: 32),
          ),
        ),
      ),
    );
  }

  Widget _pathField(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final path = _browser.path;
    const mono = TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13);
    final Widget child;
    if (_typingPath) {
      child = CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): widget.focusNode.requestFocus},
        child: TextField(
          key: ValueKey('${_key}PathInput'),
          controller: _path,
          focusNode: _pathFocus,
          onSubmitted: _goTo,
          style: mono,
          decoration: const InputDecoration(
            isDense: true,
            filled: false,
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            contentPadding: EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          ),
        ),
      );
    } else {
      final steps = path == null ? const <(String, String)>[] : _steps(path);
      child = LayoutBuilder(
        builder: (context, box) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: path == null ? null : _typePath,
          child: SingleChildScrollView(
            key: ValueKey('${_key}Path'),
            scrollDirection: Axis.horizontal,
            reverse: true,
            child: ConstrainedBox(
              constraints: BoxConstraints(minWidth: box.maxWidth),
              child: Row(
                children: [
                  for (final (i, (label, to)) in steps.indexed)
                    TextButton(
                      key: ValueKey('${_key}Crumb-$i'),
                      style: TextButton.styleFrom(
                        foregroundColor: i == steps.length - 1 ? c.ink : c.muted,
                        disabledForegroundColor: c.ink,
                        minimumSize: const Size(0, 30),
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        textStyle: mono,
                      ),
                      onPressed: i == steps.length - 1 ? null : () => _browser.open(to),
                      child: Text(label == '/' || i == steps.length - 1 ? label : '$label /'),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Container(
        height: 34,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        decoration: BoxDecoration(
          color: c.surface,
          border: Border.all(color: _typingPath ? c.brand : c.line),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            Expanded(child: child),
            if (!_typingPath && path != null)
              IconButton(
                key: ValueKey('${_key}GoTo'),
                tooltip: t.goToFolder,
                visualDensity: VisualDensity.compact,
                iconSize: 16,
                onPressed: _typePath,
                icon: const Icon(Icons.edit_outlined),
              ),
          ],
        ),
      ),
    );
  }

  List<(String, String)> _steps(String path) {
    final store = _browser.store;
    final steps = <(String, String)>[];
    var at = path;
    while (true) {
      final above = store.parent(at);
      steps.insert(0, (above == at ? at : folderLabel(at, local: _local), at));
      if (above == at) return steps;
      at = above;
    }
  }

  Widget _status(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final locale = localeOf(context);
    final browser = _browser;
    return ListenableBuilder(
      listenable: _selection,
      builder: (context, _) {
        final chosen = _selection.of(browser.entries);
        final counted = chosen.isEmpty ? browser.entries : chosen;
        final size = counted.fold<int>(0, (sum, e) => sum + (e.isDirectory ? 0 : e.size ?? 0));
        final space = browser is FileBrowser ? browser.space : null;
        return Container(
          height: 28,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: c.line)),
          ),
          child: DefaultTextStyle.merge(
            style: TextStyle(color: c.muted, fontSize: 12),
            overflow: TextOverflow.ellipsis,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    [
                      chosen.isEmpty ? t.itemCount(browser.entries.length) : t.selectedCount(chosen.length),
                      if (size > 0) ltr(formatSize(size, locale)),
                    ].join('  ·  '),
                    key: ValueKey('${_key}Status'),
                  ),
                ),
                if (space != null)
                  Text(
                    t.spaceLeft(formatSize(space.free, locale), formatSize(space.total, locale)),
                    key: ValueKey('${_key}Space'),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _browser,
    builder: (context, _) {
      final t = AppLocalizations.of(context);
      final c = context.colors;
      final browser = _browser;
      final ready = browser.path != null;
      final other = widget.other;
      return Column(
        key: ValueKey(_local ? 'localPane' : 'serverPane'),
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(6, 6, 8, 0),
            child: ListenableBuilder(
              listenable: _selection,
              builder: (context, _) {
                final chosen = _selection.of(browser.entries);
                return Row(
                  children: [
                    if (_filtering)
                      Expanded(child: _filterField(context))
                    else
                      Expanded(
                        child: Align(alignment: AlignmentDirectional.centerStart, child: _source(context)),
                      ),
                    const SizedBox(width: 4),
                    if (chosen.isNotEmpty) ...[
                      if (other != null)
                        _button(
                          'CopyOver',
                          t.copyToSide(other.title.isEmpty ? t.thisComputer : other.title),
                          widget.isFirst ? Icons.arrow_forward_rounded : Icons.arrow_back_rounded,
                          other.browser.path == null ? null : () => _do.copy(widget.side, chosen, other),
                        ),
                      if (!_local)
                        _button(
                          'Download',
                          t.download,
                          Icons.download_rounded,
                          () => _do.download(widget.side, chosen),
                        ),
                      _button(
                        'Delete',
                        t.deleteAction,
                        Icons.delete_outline_rounded,
                        () => _do.delete(browser, chosen),
                      ),
                    ] else ...[
                      if (!_filtering) _button('StartFilter', t.filterHint, Icons.search_rounded, _startFilter),
                      _button(
                        'NewFolder',
                        t.newFolder,
                        Icons.create_new_folder_outlined,
                        ready ? () => _do.newFolder(browser) : null,
                      ),
                      if (!_local) _upload(context),
                    ],
                    _view(context),
                  ],
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(6, 4, 8, 6),
            child: Row(
              children: [
                _button('Up', t.parentFolder, Icons.arrow_upward_rounded, browser.atRoot ? null : browser.up),
                _button('Refresh', t.refresh, Icons.refresh_rounded, browser.loading ? null : () => _refresh(browser)),
                const SizedBox(width: 4),
                Expanded(child: _pathField(context)),
                PlacesMenu(side: widget.side, actions: _do),
              ],
            ),
          ),
          if (browser.loading) const LinearProgressIndicator(minHeight: 2) else Container(height: 2, color: c.page),
          if (ready) BrowserProblemBar(browser: browser),
          DeletionBar(browser: browser),
          if (browser is FileBrowser) OpenedCopies(browser: browser),
          Expanded(
            child: !ready
                ? BrowserNotOpen(browser: browser)
                : FileTable(
                    browser: browser,
                    selection: _selection,
                    scroll: _scroll,
                    onOpen: (entry) => _do.open(widget.side, entry),
                    onMenu: _menu,
                    focusNode: widget.focusNode,
                    onKey: _onKey,
                    onDrop: (drag, folder) => _do.copy(other!, drag.entries, widget.side, folder: folder),
                    onDropPaths: (paths, folder) => _do.uploadPaths(paths, widget.side, folder: folder),
                  ),
          ),
          if (ready) _status(context),
        ],
      );
    },
  );

  static Future<void> _refresh(FolderBrowser browser) =>
      browser is FileBrowser && browser.dropped ? browser.reconnect() : browser.refresh();
}

List<(SortBy, String)> sortLabels(AppLocalizations t) => [
  (SortBy.name, t.sortByName),
  (SortBy.size, t.sortBySize),
  (SortBy.modified, t.sortByModified),
  (SortBy.kind, t.sortByKind),
];

class PlacesMenu extends StatelessWidget {
  const PlacesMenu({super.key, required this.side, required this.actions});

  final FilesSide side;
  final FileActions actions;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final browser = side.browser;
    final local = browser.store.isLocal;
    final favorites = local ? null : actions.places?.vault.favoriteFolders(side.title);
    final here = favorites == null ? null : actions.favorite(side);
    final recent = browser.recent.where((path) => path != browser.path).take(8).toList();

    Widget heading(String text) => Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(14, 10, 14, 4),
      child: Text(
        text,
        style: TextStyle(color: c.muted, fontSize: 12, fontWeight: FontWeight.w700),
      ),
    );
    Widget place(String id, IconData icon, String path, {String? label}) => MenuItemButton(
      key: ValueKey('place-$id-$path'),
      leadingIcon: Icon(icon, size: 18),
      onPressed: () => browser.open(path),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 320),
        child: Text(
          label ?? path,
          textDirection: label == null ? TextDirection.ltr : null,
          overflow: TextOverflow.ellipsis,
          style: label == null ? const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13) : null,
        ),
      ),
    );

    return MenuAnchor(
      menuChildren: [
        if (favorites != null && browser.path != null)
          MenuItemButton(
            key: const ValueKey('toggleFavorite'),
            leadingIcon: Icon(here == null ? Icons.star_outline_rounded : Icons.star_rounded, size: 18, color: c.brand),
            onPressed: () => actions.toggleFavorite(side),
            child: Text(here == null ? t.addFavorite : t.removeFavorite),
          ),
        MenuItemButton(
          key: const ValueKey('placeHome'),
          leadingIcon: const Icon(Icons.home_outlined, size: 18),
          onPressed: browser.start,
          child: Text(t.homeFolder),
        ),
        if (local)
          for (final drive in localDrives()) place('drive', Icons.storage_rounded, drive),
        if (favorites != null && favorites.isNotEmpty) ...[
          heading(t.favorites),
          for (final folder in favorites) place('favorite', Icons.star_rounded, folder.path),
        ],
        if (recent.isNotEmpty) ...[
          heading(t.recentFolders),
          for (final path in recent) place('recent', Icons.history_rounded, path),
        ],
      ],
      builder: (context, menu, _) => IconButton(
        key: ValueKey(local ? 'localPlaces' : 'filesPlaces'),
        tooltip: t.places,
        visualDensity: VisualDensity.compact,
        iconSize: 19,
        onPressed: () => menu.isOpen ? menu.close() : menu.open(),
        isSelected: here != null,
        selectedIcon: Icon(Icons.star_rounded, color: c.brand),
        icon: Icon(favorites == null ? Icons.bookmarks_outlined : Icons.star_outline_rounded),
      ),
    );
  }
}

class OpenedCopies extends StatelessWidget {
  const OpenedCopies({super.key, required this.browser});

  final FileBrowser browser;

  @override
  Widget build(BuildContext context) => browser.opened.isEmpty
      ? const SizedBox.shrink()
      : Column(
          children: [for (final copy in browser.opened) _OpenedCopy(browser: browser, copy: copy)],
        );
}

class _OpenedCopy extends StatelessWidget {
  const _OpenedCopy({required this.browser, required this.copy});

  final FileBrowser browser;
  final OpenedCopy copy;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final locale = localeOf(context);
    String opening() => switch (copy.version.size) {
      final size? =>
        '${t.copyOpening}  ·  ${t.sizeProgress(formatSize(copy.arrived, locale), formatSize(size, locale))}',
      null => t.copyOpening,
    };
    return ListenableBuilder(
      listenable: copy,
      builder: (context, _) {
        final (text, color) = switch (copy.state) {
          CopyState.opening => (opening(), c.muted),
          CopyState.watching => (t.copyWatching, c.muted),
          CopyState.uploading => (t.copyUploading, c.muted),
          CopyState.uploaded => (t.copyUploaded(TimeOfDay.fromDateTime(copy.uploadedAt!).format(context)), c.success),
          CopyState.changedOnServer => (t.copyChangedOnServer, c.danger),
          CopyState.failed => (
            [
              t.copyFailed(fileProblemText(t, copy.problem ?? FileProblem.failed)),
              if (copy.version.halfWritten) t.fileHalfWritten,
            ].join(' '),
            c.danger,
          ),
        };
        return Container(
          key: ValueKey('openedCopy-${copy.name}'),
          padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 8, 4),
          decoration: BoxDecoration(
            color: c.tint.withValues(alpha: 0.6),
            border: Border(bottom: BorderSide(color: c.line)),
          ),
          child: Row(
            children: [
              Icon(Icons.open_in_new_rounded, size: 16, color: c.brand),
              const SizedBox(width: 10),
              Expanded(
                child: Wrap(
                  spacing: 10,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      copy.name,
                      textDirection: TextDirection.ltr,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    Text(text, style: TextStyle(fontSize: 12.5, color: color)),
                  ],
                ),
              ),
              if (copy.state == CopyState.changedOnServer)
                TextButton(
                  key: ValueKey('copyReplace-${copy.name}'),
                  onPressed: () => copy.upload(overwrite: true),
                  child: Text(t.replaceOnServer),
                ),
              if (copy.state == CopyState.failed)
                TextButton(key: ValueKey('copyRetry-${copy.name}'), onPressed: copy.upload, child: Text(t.tryAgain)),
              IconButton(
                key: ValueKey('copyClose-${copy.name}'),
                tooltip: copy.state == CopyState.opening ? t.cancel : t.stopFollowing,
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                onPressed: () {
                  copy.close();
                  browser.openedChanged();
                },
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
        );
      },
    );
  }
}
