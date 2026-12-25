import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';

import '../files/files_platform.dart';
import '../files/opened_copy.dart';
import '../files/transfers.dart';
import '../l10n/app_localizations.dart';
import '../local/local_browser.dart';
import '../settings/device_settings.dart';
import '../ssh/file_browser.dart';
import '../theme.dart';
import 'desktop_sidebar.dart' show isDesktopLayout;
import 'deletion_bar.dart';
import 'file_actions.dart';
import 'file_pane.dart';
import 'file_problem.dart';
import 'file_table.dart' show FileSelection;
import 'file_texts.dart';
import 'server_picker.dart';
import 'transfers_view.dart';

export 'file_texts.dart' show fileProblemText, formatSize;

class FilesPage extends StatefulWidget {
  const FilesPage({
    super.key,
    required this.browser,
    required this.title,
    required this.settings,
    this.places,
    this.platform = const FilesPlatform(),
    this.center,
    this.localBrowser,
  });

  final FileBrowser browser;

  final String title;
  final DeviceSettingsStore settings;

  final ServerPlaces? places;
  final FilesPlatform platform;

  final TransferCenter? center;

  final LocalBrowser? localBrowser;

  @override
  State<FilesPage> createState() => FilesPageState();
}

class FilesPageState extends State<FilesPage> {
  FileBrowser get _main => widget.browser;
  List<FilesSide> get _sides => _main.sides;
  FilesSide get _mainSide => (browser: _main, title: widget.title);

  TransferCenter get _center => widget.center ?? TransferCenter.instance;
  late final _do = FileActions(
    this,
    settings: widget.settings,
    platform: widget.platform,
    center: _center,
    places: widget.places,
  );

  final _focus = <FolderBrowser, FocusNode>{};
  final _keys = <FolderBrowser, GlobalKey>{};
  late int _active;

  final _selection = FileSelection();
  final _filter = TextEditingController();
  var _filtering = false;
  String? _shown;

  @override
  void initState() {
    super.initState();
    if (_sides.isEmpty) {
      if (widget.platform.hasLocalFiles) {
        _sides.add((browser: widget.localBrowser ?? LocalBrowser(), title: ''));
      }
      _sides.add(_mainSide);
      for (final side in _sides) {
        side.browser.view = widget.settings.value.filesView;
      }
    }
    _active = _sides.length - 1;
    _main.addListener(_follow);
    _selection.addListener(_redraw);
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
    if (widget.platform.opensPrograms) {
      widget.platform.temporary().then(OpenedCopy.cleanUp).ignore();
    }
  }

  @override
  void dispose() {
    _main.removeListener(_follow);
    _selection.dispose();
    _filter.dispose();
    for (final node in _focus.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _redraw() => setState(() {});

  void _start() {
    if (!mounted) return;
    for (final side in _sides) {
      if (side.browser.path == null && !side.browser.loading && side.browser.problem == null) side.browser.start();
    }
  }

  void _follow() {
    if (_main.path == _shown) return;
    _shown = _main.path;
    _selection.clear();
    _filter.clear();
    _filtering = false;
  }

  FocusNode _focusOf(FolderBrowser browser) =>
      _focus[browser] ??= FocusNode(debugLabel: browser.store.isLocal ? 'localFiles' : 'files');

  void _put(int i, FilesSide side) {
    final old = _sides[i].browser;
    if (side.browser.path == null) side.browser.view = widget.settings.value.filesView;
    setState(() => _sides[i] = side);
    if (old != _main) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
    _main.openedChanged();
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  Future<void> _pickFor(int i) async {
    final side = await widget.places!.pick(context, title: AppLocalizations.of(context).chooseServer);
    if (side == null) return;
    if (!mounted) return side.browser.dispose();
    if (i < _sides.length) return _put(i, side);
    side.browser.view = widget.settings.value.filesView;
    setState(() => _sides.add(side));
    _main.openedChanged();
    await _onePane(false);
    _start();
  }

  Future<void> _onePane(bool on) => widget.settings.update(widget.settings.value.copyWith(filesOnePane: on));

  void _swap() => setState(() {
    final first = _sides.removeAt(0);
    _sides.add(first);
    _active = 1 - _active;
  });

  List<({String id, String label, IconData icon, VoidCallback run})> _sourcesFor(int i) {
    final t = AppLocalizations.of(context);
    final places = widget.places;
    final now = _sides[i].browser;
    return [
      if (widget.platform.hasLocalFiles && !now.store.isLocal)
        (
          id: 'local',
          label: t.thisComputer,
          icon: Icons.computer_outlined,
          run: () => _put(i, (browser: LocalBrowser(), title: '')),
        ),
      if (_sides.every((side) => side.browser != _main))
        (id: 'main', label: widget.title, icon: Icons.dns_outlined, run: () => _put(i, _mainSide)),
      if (places != null) ...[
        for (final server in places.open())
          (
            id: 'open-${server.label}',
            label: server.label,
            icon: Icons.terminal_rounded,
            run: () => _put(i, (browser: server.files(), title: server.label)),
          ),
        (id: 'other', label: t.otherServer, icon: Icons.dns_outlined, run: () => _pickFor(i)),
      ],
    ];
  }

  Widget _pane(int i, {required bool alone}) {
    final side = _sides[i];
    final other = alone ? null : _sides[1 - i];
    return Listener(
      onPointerDown: (_) => _active = i,
      child: FilePane(
        key: _keys[side.browser] ??= GlobalObjectKey(side.browser),
        side: side,
        other: other,
        isFirst: i == 0,
        actions: _do,
        focusNode: _focusOf(side.browser),
        sources: () => _sourcesFor(i),
        onSwitch: other == null
            ? null
            : () {
                _active = 1 - i;
                _focusOf(other.browser).requestFocus();
              },
      ),
    );
  }

  Widget _desktop(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return ListenableBuilder(
      listenable: Listenable.merge([widget.settings, widget.places?.vault]),
      builder: (context, _) {
        final canPair = _sides.length == 2;
        final pair = canPair && !widget.settings.value.filesOnePane;
        final link = TextButton.styleFrom(foregroundColor: c.muted);
        const small = TextStyle(fontSize: 12.5);
        return Scaffold(
          backgroundColor: c.page,
          body: Column(
            children: [
              Expanded(
                child: pair
                    ? _SplitView(
                        share: widget.settings.value.filesSplit,
                        onShare: (share) =>
                            widget.settings.update(widget.settings.value.copyWith(filesSplit: share)).ignore(),
                        first: _pane(0, alone: false),
                        second: _pane(1, alone: false),
                      )
                    : _pane(_active, alone: true),
              ),
              Container(
                height: 36,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: c.line)),
                ),
                child: Row(
                  children: [
                    if (canPair || widget.places != null)
                      TextButton.icon(
                        key: const ValueKey('toggleTwoPanes'),
                        style: link,
                        onPressed: () => canPair ? _onePane(pair) : _pickFor(1),
                        icon: Icon(pair ? Icons.crop_square_rounded : Icons.vertical_split_outlined, size: 16),
                        label: Text(pair ? t.oneSide : t.twoSides, style: small),
                      ),
                    if (pair)
                      TextButton.icon(
                        key: const ValueKey('swapSides'),
                        style: link,
                        onPressed: _swap,
                        icon: const Icon(Icons.swap_horiz_rounded, size: 16),
                        label: Text(t.swapSides, style: small),
                      ),
                    const SizedBox(width: 12),
                    if (pair)
                      Expanded(
                        child: Text(
                          t.dragBetweenPanes,
                          textAlign: TextAlign.end,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: c.muted, fontSize: 12.5),
                        ),
                      ),
                    const SizedBox(width: 8),
                  ],
                ),
              ),
              TransfersPanel(center: _center, platform: widget.platform),
            ],
          ),
        );
      },
    );
  }

  Future<void> _addMenu(String action) async {
    switch (action) {
      case 'files':
        await _do.upload(_mainSide);
      case 'folder':
        await _do.upload(_mainSide, folder: true);
      case 'new':
        await _do.newFolder(_main);
    }
  }

  AppBar _selectionBar(BuildContext context, List<RemoteEntry> chosen) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return AppBar(
      backgroundColor: c.desk,
      foregroundColor: c.deskInk,
      leading: IconButton(
        key: const ValueKey('selectionClear'),
        tooltip: t.cancel,
        icon: const Icon(Icons.close_rounded),
        onPressed: _selection.clear,
      ),
      title: Text(t.selectedCount(chosen.length), key: const ValueKey('selectionCount')),
      actions: [
        IconButton(
          key: const ValueKey('selectionAll'),
          tooltip: t.selectAll,
          color: c.deskMuted,
          icon: const Icon(Icons.select_all_rounded),
          onPressed: () => _selection.selectAll(_main.entries),
        ),
        IconButton(
          key: const ValueKey('selectionDownload'),
          tooltip: t.download,
          color: c.deskMuted,
          icon: const Icon(Icons.download_rounded),
          onPressed: () => _withChosen((entries) => _do.download(_mainSide, entries)),
        ),
        IconButton(
          key: const ValueKey('selectionDelete'),
          tooltip: t.deleteAction,
          color: c.deskMuted,
          icon: const Icon(Icons.delete_outline_rounded),
          onPressed: () => _withChosen((entries) => _do.delete(_main, entries)),
        ),
        PopupMenuButton<FileAction>(
          key: const ValueKey('selectionMore'),
          tooltip: t.moreActions,
          iconColor: c.deskMuted,
          onSelected: (action) async {
            await action.run();
            _selection.clear();
          },
          itemBuilder: (_) => actionItems(_do.about(_mainSide, chosen)),
        ),
      ],
    );
  }

  Future<void> _withChosen(Future<void> Function(List<RemoteEntry> entries) act) async {
    final chosen = _selection.of(_main.entries);
    _selection.clear();
    await act(chosen);
  }

  AppBar _bar(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final ready = _main.path != null;
    PopupMenuItem<String> item(String value, String key, IconData icon, String label) => PopupMenuItem(
      key: ValueKey(key),
      value: value,
      child: Row(children: [Icon(icon, size: 20), const SizedBox(width: 12), Text(label)]),
    );
    return AppBar(
      backgroundColor: c.desk,
      foregroundColor: c.deskInk,
      titleSpacing: (ModalRoute.canPopOf(context) ?? false) ? 0 : 16,
      title: _filtering
          ? TextField(
              key: const ValueKey('filesFilter'),
              controller: _filter,
              autofocus: true,
              onChanged: _main.setFilter,
              cursorColor: c.deskBright,
              style: TextStyle(color: c.deskInk, fontSize: 16),
              decoration: InputDecoration(
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                hintText: t.filterHint,
                hintStyle: TextStyle(color: c.deskMuted),
              ),
            )
          : Text(t.filesTitle, style: const TextStyle(fontWeight: FontWeight.w700)),
      actions: [
        IconButton(
          key: const ValueKey('filesStartFilter'),
          tooltip: _filtering ? t.cancel : t.filterHint,
          color: c.deskMuted,
          icon: Icon(_filtering ? Icons.close_rounded : Icons.search_rounded),
          onPressed: ready
              ? () {
                  setState(() => _filtering = !_filtering);
                  _filter.clear();
                  _main.setFilter('');
                }
              : null,
        ),
        PopupMenuButton<VoidCallback>(
          key: const ValueKey('filesView'),
          tooltip: t.viewOptions,
          iconColor: c.deskMuted,
          icon: const Icon(Icons.tune_rounded),
          onSelected: (run) => run(),
          itemBuilder: (_) => [
            CheckedPopupMenuItem(
              key: const ValueKey('filesShowHidden'),
              value: () => _do.showHidden(_main),
              checked: _main.showHidden,
              child: Text(t.showHiddenFiles),
            ),
            const PopupMenuDivider(),
            for (final (by, label) in sortLabels(t))
              PopupMenuItem(
                key: ValueKey('filesSort-${by.name}'),
                value: () => _do.sortBy(_main, by),
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    _main.sortBy != by
                        ? null
                        : _main.reversed
                        ? Icons.arrow_upward_rounded
                        : Icons.arrow_downward_rounded,
                  ),
                  title: Text(label),
                ),
              ),
            const PopupMenuDivider(),
            PopupMenuItem(
              key: const ValueKey('filesRefresh'),
              value: _refresh,
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.refresh_rounded),
                title: Text(t.refresh),
              ),
            ),
          ],
        ),
        PopupMenuButton<String>(
          key: const ValueKey('filesUpload'),
          tooltip: t.upload,
          enabled: ready,
          iconColor: c.deskBright,
          icon: const Icon(Icons.add_rounded, size: 28),
          onSelected: _addMenu,
          itemBuilder: (_) => [
            item('files', 'filesUploadFiles', Icons.upload_file_outlined, t.uploadFiles),
            item('folder', 'filesUploadFolder', Icons.drive_folder_upload_outlined, t.uploadFolder),
            item('new', 'filesNewFolder', Icons.create_new_folder_outlined, t.newFolder),
          ],
        ),
        const SizedBox(width: 4),
      ],
    );
  }

  Future<void> _refresh() => _main.dropped ? _main.reconnect() : _main.refresh();

  bool get stepsBack => !isDesktopLayout(context) && (_filtering || _selection.of(_main.entries).isNotEmpty);

  Widget _phone(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return ListenableBuilder(
      listenable: Listenable.merge([_main, widget.places?.vault]),
      builder: (context, _) {
        final entries = _main.entries;
        final chosen = _selection.of(entries);
        return PopScope(
          canPop: !stepsBack,
          onPopInvokedWithResult: (popped, _) {
            if (popped) return;
            _selection.clear();
            _filter.clear();
            _main.setFilter('');
            setState(() => _filtering = false);
          },
          child: Scaffold(
            appBar: chosen.isEmpty ? _bar(context) : _selectionBar(context, chosen),
            body: SafeArea(
              child: Column(
                children: [
                  _PathBar(side: _mainSide, actions: _do),
                  if (_main.path != null) BrowserProblemBar(browser: _main),
                  if (_main.loading) const LinearProgressIndicator(minHeight: 2),
                  DeletionBar(browser: _main),
                  Expanded(
                    child: _main.path == null
                        ? BrowserNotOpen(browser: _main)
                        : RefreshIndicator(
                            onRefresh: _refresh,
                            child: entries.isEmpty
                                ? ListView(
                                    children: [
                                      if (!_main.loading)
                                        Padding(
                                          padding: const EdgeInsets.all(48),
                                          child: Text(
                                            _main.filter.isEmpty ? t.folderEmpty : t.nothingMatches,
                                            textAlign: TextAlign.center,
                                            style: TextStyle(color: c.muted),
                                          ),
                                        ),
                                    ],
                                  )
                                : ListView.separated(
                                    physics: const AlwaysScrollableScrollPhysics(),
                                    itemCount: entries.length,
                                    separatorBuilder: (_, _) => Divider(height: 1, color: c.line),
                                    itemBuilder: (context, i) => _EntryTile(
                                      entry: entries[i],
                                      selected: _selection.contains(entries[i]),
                                      actions: () => _do.about(_mainSide, [entries[i]]),
                                      onLongPress: () => _selection.toggle(entries[i]),
                                      onTap: () => _selection.isEmpty
                                          ? _do.open(_mainSide, entries[i])
                                          : _selection.toggle(entries[i]),
                                    ),
                                  ),
                          ),
                  ),
                  if (_main.space case final space?)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                      decoration: BoxDecoration(
                        border: Border(top: BorderSide(color: c.line)),
                      ),
                      child: Text(
                        '${t.itemCount(entries.length)}  ·  '
                        '${t.spaceLeft(formatSize(space.free, localeOf(context)), formatSize(space.total, localeOf(context)))}',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: c.muted, fontSize: 12),
                      ),
                    ),
                  TransferStrip(center: _center, platform: widget.platform, always: true),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) =>
      ConflictAsker(center: _center, child: isDesktopLayout(context) ? _desktop(context) : _phone(context));
}

class _SplitView extends StatefulWidget {
  const _SplitView({required this.share, required this.onShare, required this.first, required this.second});

  final double share;
  final ValueChanged<double> onShare;
  final Widget first;
  final Widget second;

  @override
  State<_SplitView> createState() => _SplitViewState();
}

class _SplitViewState extends State<_SplitView> {
  static const _line = 7.0;
  static const _least = 340.0;
  double? _dragged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth - _line;
        final least = (_least / width).clamp(0.0, 0.5);
        final share = (_dragged ?? widget.share).clamp(least, 1 - least);
        return Row(
          children: [
            SizedBox(width: width * share, child: widget.first),
            MouseRegion(
              cursor: SystemMouseCursors.resizeColumn,
              child: GestureDetector(
                key: const ValueKey('filesDivider'),
                behavior: HitTestBehavior.opaque,
                dragStartBehavior: DragStartBehavior.down,
                onHorizontalDragUpdate: (d) => setState(
                  () => _dragged = (share + (rtl ? -d.delta.dx : d.delta.dx) / width).clamp(least, 1 - least),
                ),
                onHorizontalDragEnd: (_) {
                  if (_dragged case final moved?) widget.onShare(moved);
                  _dragged = null;
                },
                onDoubleTap: () => widget.onShare(0.5),
                child: SizedBox(
                  width: _line,
                  height: double.infinity,
                  child: Center(child: Container(width: 1, color: c.line)),
                ),
              ),
            ),
            Expanded(child: widget.second),
          ],
        );
      },
    );
  }
}

class _PathBar extends StatelessWidget {
  const _PathBar({required this.side, required this.actions});

  final FilesSide side;
  final FileActions actions;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final browser = side.browser;
    return Container(
      decoration: BoxDecoration(
        color: c.page,
        border: Border(bottom: BorderSide(color: c.line)),
      ),
      padding: const EdgeInsetsDirectional.fromSTEB(4, 6, 4, 6),
      child: Row(
        children: [
          IconButton(
            key: const ValueKey('filesUp'),
            tooltip: t.parentFolder,
            onPressed: browser.atRoot ? null : browser.up,
            icon: const Icon(Icons.arrow_upward_rounded),
          ),
          Expanded(
            child: InkWell(
              key: const ValueKey('filesGoTo'),
              onTap: browser.path == null ? null : () => actions.goTo(browser),
              borderRadius: BorderRadius.circular(8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    side.title,
                    textDirection: TextDirection.ltr,
                    textAlign: startOf(context),
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: c.muted, fontSize: 12),
                  ),
                  Text(
                    browser.path ?? '',
                    key: const ValueKey('filesPath'),
                    textDirection: TextDirection.ltr,
                    textAlign: startOf(context),
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 14, fontWeight: FontWeight.w700),
                  ),
                ],
              ),
            ),
          ),
          PlacesMenu(side: side, actions: actions),
        ],
      ),
    );
  }
}

class _EntryTile extends StatelessWidget {
  const _EntryTile({
    required this.entry,
    required this.selected,
    required this.actions,
    required this.onTap,
    required this.onLongPress,
  });

  final RemoteEntry entry;
  final bool selected;
  final List<FileAction?> Function() actions;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final locale = localeOf(context);
    final muted = TextStyle(color: c.muted, fontSize: 12);
    final mono = muted.copyWith(fontFamily: 'JetBrainsMono', fontSize: 11.5);
    final owner = [?entry.owner, ?entry.group].join(':');
    return ListTile(
      key: ValueKey('entry-${entry.name}'),
      onTap: onTap,
      onLongPress: onLongPress,
      selected: selected,
      selectedTileColor: c.brand.withValues(alpha: 0.12),
      contentPadding: const EdgeInsetsDirectional.only(start: 16, end: 4),
      leading: Icon(
        selected
            ? Icons.check_circle_rounded
            : entry.isDirectory
            ? Icons.folder_rounded
            : Icons.insert_drive_file_outlined,
        color: entry.isDirectory || selected ? c.brand : c.muted,
      ),
      title: Text(
        entry.name,
        textDirection: TextDirection.ltr,
        textAlign: startOf(context),
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontWeight: entry.isDirectory ? FontWeight.w600 : FontWeight.w400,
          color: entry.isHidden ? c.muted : c.ink,
        ),
      ),
      subtitle: Wrap(
        spacing: 10,
        children: [
          if (!entry.isDirectory && entry.size != null)
            Text(formatSize(entry.size!, locale), textDirection: TextDirection.ltr, style: muted),
          if (entry.modified != null) Text(formatDate(entry.modified!, locale), style: muted),
          if (entry.permissions != null)
            Text(permissionString(entry.permissions!), textDirection: TextDirection.ltr, style: mono),
          if (owner.isNotEmpty) Text(owner, textDirection: TextDirection.ltr, style: mono),
        ],
      ),
      trailing: PopupMenuButton<FileAction>(
        key: ValueKey('entryMenu-${entry.name}'),
        tooltip: t.moreActions,
        onSelected: (action) => action.run(),
        itemBuilder: (_) => actionItems(actions()),
      ),
    );
  }
}
