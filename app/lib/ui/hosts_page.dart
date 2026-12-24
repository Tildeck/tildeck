import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../cloud/cloud_refresher.dart';
import '../l10n/app_localizations.dart';
import '../local/local_shell.dart';
import '../settings/device_settings.dart';
import '../ssh/quick_target.dart';
import '../ssh/ssh_connector.dart';
import '../theme.dart';
import '../vault/host_folders.dart';
import '../vault/host_list.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'cloud_group_line.dart';
import 'connect_host.dart';
import 'draft_editing.dart';
import 'group_dialogs.dart';
import 'group_editor_page.dart';
import 'host_actions.dart';
import 'host_card.dart';
import 'host_editor_page.dart';
import 'import_hosts.dart';
import 'local_shells.dart';
import 'quick_connect.dart';
import 'scroll_into_view.dart';
import 'tags.dart';
import 'undo.dart';

export '../vault/host_list.dart' show hostMatches;
export '../vault/host_settings.dart' show jumpCandidatesFor, jumpChainOf;
export 'connect_host.dart' show connectionTargetFor;
export 'host_editor_page.dart' show HostEditorPage, defaultPortOf, terminalTypes;

class HostsPage extends StatefulWidget {
  const HostsPage({
    super.key,
    required this.vault,
    required this.onConnect,
    this.localShells,
    this.sections,
    this.desktop = false,
    this.searchFocus,
    this.onFiles,
    this.onOpenWorkspace,
    this.settings,
  });

  final Vault vault;
  final void Function(ConnectionTarget target) onConnect;

  /// The shells for local terminals; null looks for them on the desktop.
  final List<LocalShell>? localShells;

  final Widget? sections;

  /// In the desktop layout: the hosts as a grid, edited in a side panel,
  /// and no buttons for what the sidebar has.
  final bool desktop;

  /// The search field's focus, for the new connection shortcut.
  final FocusNode? searchFocus;

  final ValueChanged<HostEntry>? onFiles;
  final ValueChanged<WorkspaceEntry>? onOpenWorkspace;
  final DeviceSettingsStore? settings;

  @override
  State<HostsPage> createState() => _HostsPageState();
}

class _Panel {
  const _Panel({this.host, this.template, this.group});

  final HostEntry? host;
  final HostEntry? template;
  final String? group;
}

class _HostsPageState extends State<HostsPage> {
  final _search = TextEditingController();
  final _scroll = ScrollController();
  final _guard = EditorGuard();
  final _listKey = GlobalKey();

  final _collapsed = <String>{};
  var _filterTags = const <String>{};
  var _selected = const <String>{};
  String? _anchor;
  _Panel? _panel;
  bool _dragging = false;
  String? _dropGroup;
  int _highlighted = 0;
  double _scrollStep = 0;
  Timer? _dragScroll;

  Vault get vault => widget.vault;

  late final _found = localTerminalsSupported ? findLocalShells() : const <LocalShell>[];

  List<LocalShell> get _shells => switch (widget.localShells ?? _found) {
    [] => const [],
    final found => shellsFor(widget.settings?.value ?? const DeviceSettings(), found),
  };

  String get _query => _search.text;
  bool get _filtered => _query.trim().isNotEmpty || _filterTags.isNotEmpty;

  HostList _hostList() =>
      HostList.of(vault, query: _query, tags: _filterTags, sort: vault.preferences.hostSort ?? HostSort.name);

  List<String> _shownGroups(HostList list) => [
    for (final group in list.groups)
      if (_filtered || !headerHidden(group, _collapsed)) group,
  ];

  bool _hostsShown(String group) => _filtered || !hostsHidden(group, _collapsed);

  List<HostEntry> _visibleHosts() {
    final list = _hostList();
    return [
      for (final group in _shownGroups(list))
        if (_hostsShown(group)) ...list.hostsIn(group),
    ];
  }

  List<HostEntry> get _selectedHosts => [
    for (final host in vault.hosts)
      if (_selected.contains(host.id)) host,
  ];

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    CloudRefresher.of(vault).refreshOnStart().ignore();
    if (widget.desktop && unfinishedHost(vault) != null) {
      _panel = _Panel(host: vault.entry<HostEntry>(unfinishedHost(vault)!.id));
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    _dragScroll?.cancel();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  bool get _onTop => mounted && Visibility.of(context) && (ModalRoute.of(context)?.isCurrent ?? true);

  static bool get _typing =>
      FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<EditableText>() != null;

  bool _onKey(KeyEvent event) {
    if (!widget.desktop || event is! KeyDownEvent || !_onTop || _typing) return false;
    if (const SingleActivator(LogicalKeyboardKey.keyA, control: true).accepts(event, HardwareKeyboard.instance)) {
      setState(() => _selected = {for (final host in _visibleHosts()) host.id});
      return true;
    }
    if (_selected.isEmpty) return false;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _clearSelection();
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.delete) {
      _deleteSelected();
      return true;
    }
    return false;
  }

  void _clearSelection() => setState(() => _selected = const {});

  void _toggle(HostEntry host) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _anchor = host.id;
      _selected = _selected.contains(host.id)
          ? {
              for (final id in _selected)
                if (id != host.id) id,
            }
          : {..._selected, host.id};
    });
  }

  void _selectUpTo(HostEntry host) {
    FocusManager.instance.primaryFocus?.unfocus();
    final ids = [for (final h in _visibleHosts()) h.id];
    final from = _anchor == null ? -1 : ids.indexOf(_anchor!);
    final to = ids.indexOf(host.id);
    if (from < 0 || to < 0) return _toggle(host);
    setState(() => _selected = {..._selected, ...ids.sublist(from < to ? from : to, (from < to ? to : from) + 1)});
  }

  void _tap(HostEntry host) {
    final keys = HardwareKeyboard.instance;
    if (widget.desktop && keys.isShiftPressed) {
      _selectUpTo(host);
    } else if (_selected.isNotEmpty || (widget.desktop && (keys.isControlPressed || keys.isMetaPressed))) {
      _toggle(host);
    } else {
      _connect(host);
    }
  }

  Future<void> _connect(HostEntry host, {ConnectionProtocol? protocol}) async {
    final target = await connectionTargetFor(context, vault, host, protocol: protocol);
    if (target != null) widget.onConnect(target);
  }

  Future<void> _connectAll(List<HostEntry> hosts) async {
    if (hosts.isEmpty || !await _confirmOpening(hosts.length)) return;
    for (final host in hosts) {
      if (!mounted) return;
      await _connect(host);
    }
  }

  Future<bool> _confirmOpening(int count) async {
    if (count <= 5) return true;
    final t = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t.openFolderHostsTitle(count)),
        content: Text(t.openSeveralBody),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t.cancel)),
          FilledButton(
            key: const ValueKey('openFolderConfirm'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(t.openFolderHosts),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }

  void _closePanel() => setState(() => _panel = null);

  Future<void> _open(_Panel panel) async {
    if (widget.desktop) {
      if (await _guard.mayLeave() && mounted) setState(() => _panel = panel);
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => panel.group != null
            ? GroupEditorPage(vault: vault, name: panel.group!)
            : HostEditorPage(vault: vault, host: panel.host, template: panel.template),
      ),
    );
  }

  void _addHost({String group = ''}) => _open(
    _Panel(
      template: group.isEmpty ? null : HostEntry(id: vault.newId(), name: '', group: group, host: '', username: ''),
    ),
  );

  Future<void> _duplicate(List<HostEntry> hosts) async {
    final copies = await duplicateHosts(context, vault, hosts);
    if (!mounted) return;
    if (copies.length == 1) {
      await _open(_Panel(host: copies.single));
    } else {
      setState(() => _selected = {for (final copy in copies) copy.id});
    }
  }

  Future<void> _deleteSelected() async {
    if (await deleteHosts(context, vault, _selectedHosts) && mounted) _clearSelection();
  }

  Future<void> _onAction(HostAction action, HostEntry host) async {
    switch (action) {
      case HostAction.connect:
        await _connect(host);
      case HostAction.connectSsh:
        await _connect(host, protocol: ConnectionProtocol.ssh);
      case HostAction.connectTelnet:
        await _connect(host, protocol: ConnectionProtocol.telnet);
      case HostAction.files:
        widget.onFiles?.call(host);
      case HostAction.edit:
        await _open(_Panel(host: host));
      case HostAction.select:
        _toggle(host);
      case HostAction.move:
        await moveHostsWithDialog(context, vault, [host]);
      case HostAction.duplicate:
        await _duplicate([host]);
      case HostAction.copyCommand:
        await copyForHost(context, sshCommandFor(vault, host));
      case HostAction.copyLink:
        await copyForHost(context, sshLinkFor(vault, host));
      case HostAction.delete:
        await deleteHosts(context, vault, [host]);
    }
  }

  void _toggleTag(String tag) => setState(() {
    _filterTags = _filterTags.contains(tag)
        ? {
            for (final x in _filterTags)
              if (x != tag) x,
          }
        : {..._filterTags, tag};
  });

  void _toggleFolder(String path) =>
      setState(() => _collapsed.contains(path) ? _collapsed.remove(path) : _collapsed.add(path));

  void _setPreferences(PreferencesEntry preferences) => vault.put(preferences);

  Future<void> _connectQuickly(QuickTarget target) => _connect(quickHost(vault, target));

  QuickTarget? _quickTarget() {
    final target = QuickTarget.parse(_query);
    if (target == null || !target.mayBeSearch) return target;
    final saved = savedHostAt(vault, target);
    return saved != null && _visibleHosts().any((host) => host.id == saved.id) ? null : target;
  }

  List<Object> _results() {
    if (_query.trim().isEmpty) return const [];
    final target = _quickTarget();
    final hosts = _visibleHosts();
    return target == null
        ? hosts
        : target.mayBeSearch
        ? [...hosts, target]
        : [target, ...hosts];
  }

  Object? get _marked {
    final found = _results();
    return found.isEmpty ? null : found[_highlighted.clamp(0, found.length - 1)];
  }

  void _searched() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    final typed = _query.trim().toLowerCase();
    final whole = _results().indexWhere(
      (found) => found is HostEntry && (found.host.toLowerCase() == typed || found.name.toLowerCase() == typed),
    );
    setState(() => _highlighted = max(whole, 0));
  }

  KeyEventResult _onSearchKey(FocusNode _, KeyEvent event) {
    final step = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowDown => 1,
      LogicalKeyboardKey.arrowUp => -1,
      _ => 0,
    };
    final found = step == 0 ? 0 : _results().length;
    if (found == 0 || event is KeyUpEvent) return KeyEventResult.ignored;
    setState(() => _highlighted = (_highlighted + step).clamp(0, found - 1));
    return KeyEventResult.handled;
  }

  void _submitSearch(String _) {
    switch (_marked) {
      case final HostEntry host:
        _connect(host);
      case final QuickTarget target:
        _connectQuickly(target);
    }
  }

  List<HostEntry> _recent() {
    final seen = <String>{};
    final hosts = <HostEntry>[];
    for (final entry in vault.history) {
      final host = vault.entry<HostEntry>(entry.hostId);
      if (host != null && seen.add(host.id)) hosts.add(host);
      if (hosts.length == 5) break;
    }
    return hosts;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([vault, widget.settings]),
    builder: (context, _) {
      if (_selected.any((id) => vault.entry<HostEntry>(id) == null)) {
        _selected = {
          for (final id in _selected)
            if (vault.entry<HostEntry>(id) != null) id,
        };
      }
      return PopScope(
        canPop: _selected.isEmpty || !Visibility.of(context),
        onPopInvokedWithResult: (popped, _) {
          if (!popped && _selected.isNotEmpty) _clearSelection();
        },
        child: widget.desktop ? _desktop(context) : _phone(context),
      );
    },
  );

  static const _panelWidth = 460.0;
  static const _narrowestList = 400.0;

  Widget _desktop(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final panel = _panel;
      final both = box.maxWidth >= _panelWidth + _narrowestList;
      return Row(
        children: [
          if (panel == null || both)
            Expanded(
              child: Column(
                children: [
                  _desktopHeader(context),
                  Expanded(
                    child: _hostLines(
                      context,
                      padding: const EdgeInsetsDirectional.fromSTEB(28, 0, 28, 32),
                      above: [..._notices(context), if (!_filtered) ..._shortcuts(context)],
                    ),
                  ),
                ],
              ),
            ),
          if (panel != null) _PanelEntrance(child: _editorPanel(context, panel, both ? _panelWidth : box.maxWidth)),
        ],
      );
    },
  );

  Widget _editorPanel(BuildContext context, _Panel panel, double width) => Container(
    width: width,
    decoration: BoxDecoration(
      border: BorderDirectional(start: BorderSide(color: context.colors.line)),
    ),
    child: panel.group != null
        ? GroupEditorPage(key: ObjectKey(panel), vault: vault, name: panel.group!, onDone: _closePanel, guard: _guard)
        : HostEditorPage(
            key: ObjectKey(panel),
            vault: vault,
            host: panel.host,
            template: panel.template,
            onDone: _closePanel,
            guard: _guard,
          ),
  );

  Widget _phone(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 720),
      child: Column(
        children: [
          _phoneSearch(context),
          Expanded(
            child: _hostLines(
              context,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
              above: [
                ..._notices(context),
                if (!_filtered) ...[
                  const SizedBox(height: 4),
                  _phoneAdding(context),
                  if (widget.sections case final sections?) ...[const SizedBox(height: 12), sections],
                  ..._shortcuts(context),
                ],
              ],
            ),
          ),
          if (_selected.isNotEmpty)
            Material(
              color: context.colors.surface,
              elevation: 8,
              child: SafeArea(top: false, child: _selectionBar(context, iconsOnly: true)),
            ),
        ],
      ),
    ),
  );

  Widget _searchField(BuildContext context) {
    final t = AppLocalizations.of(context);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onSearchKey,
      child: TextField(
        key: const ValueKey('hostSearch'),
        focusNode: widget.searchFocus,
        controller: _search,
        onChanged: (_) => _searched(),
        onSubmitted: _submitSearch,
        decoration: InputDecoration(
          prefixIcon: const Icon(Icons.search_rounded, size: 20),
          hintText: t.searchOrConnect,
          isDense: true,
          suffixIcon: _query.isEmpty
              ? null
              : IconButton(
                  tooltip: t.clearSearch,
                  icon: const Icon(Icons.close_rounded, size: 18),
                  onPressed: () => setState(_search.clear),
                ),
        ),
      ),
    );
  }

  Widget _quickTile(BuildContext context, QuickTarget target) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final marked = _marked is QuickTarget;
    return ScrollIntoView(
      when: marked,
      child: Padding(
        padding: const EdgeInsets.only(top: 10, bottom: 2),
        child: Material(
          color: c.brand.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(12),
          child: ListTile(
            key: const ValueKey('quickTarget'),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: marked ? BorderSide(color: c.brand, width: 1.5) : BorderSide.none,
            ),
            leading: Icon(Icons.bolt_rounded, color: c.brand),
            title: Text(t.connectTo(target.label), style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text(target.telnet ? 'Telnet' : 'SSH', style: TextStyle(color: c.muted)),
            onTap: () => _connectQuickly(target),
          ),
        ),
      ),
    );
  }

  List<Widget> _notices(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return [
      if (vault.damaged.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 4),
          child: Text(t.damagedRecords, style: TextStyle(color: c.danger)),
        ),
      if (_filterTags.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 10, bottom: 2),
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final tag in _filterTags)
                InputChip(
                  key: ValueKey('activeTag-$tag'),
                  avatar: Icon(Icons.sell_outlined, size: 16, color: c.brand),
                  label: Text(tag),
                  deleteButtonTooltipMessage: t.clearFilter,
                  onDeleted: () => _toggleTag(tag),
                ),
              TextButton(
                key: const ValueKey('clearTags'),
                onPressed: () => setState(() => _filterTags = const {}),
                child: Text(t.clearFilter),
              ),
            ],
          ),
        ),
    ];
  }

  List<Widget> _shortcuts(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final recent = _recent();
    Widget title(String text) => Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 8),
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelLarge?.copyWith(color: c.muted, fontWeight: FontWeight.w700),
      ),
    );
    return [
      if (vault.workspaces.isNotEmpty) ...[
        title(t.workspacesTitle),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final workspace in vault.workspaces)
              InputChip(
                key: ValueKey('workspace-${workspace.id}'),
                avatar: Icon(Icons.dashboard_outlined, size: 18, color: c.brand),
                label: Text(t.workspaceChip(workspace.name, workspace.hostIds.length)),
                onPressed: () => widget.onOpenWorkspace?.call(workspace),
                deleteButtonTooltipMessage: t.deleteWorkspace,
                onDeleted: () => _deleteWorkspace(workspace),
              ),
          ],
        ),
      ],
      if (recent.isNotEmpty) ...[
        title(t.recentTitle),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final host in recent)
              ActionChip(
                key: ValueKey('recent-${host.id}'),
                avatar: Icon(Icons.history_rounded, size: 18, color: c.brand),
                label: Text(host.name),
                onPressed: () => _connect(host),
              ),
          ],
        ),
      ],
    ];
  }

  Future<void> _deleteWorkspace(WorkspaceEntry workspace) async {
    final t = AppLocalizations.of(context);
    await deleteWithUndo(context, vault, workspace, t.workspaceDeleted(workspace.name));
  }

  Widget _localTerminalButton() => LocalTerminalButton(shells: _shells, onOpen: widget.onConnect);

  void _quickConnect() => showQuickConnect(context, vault, asDialog: widget.desktop, onConnect: widget.onConnect);

  Widget _desktopHeader(BuildContext context) {
    final t = AppLocalizations.of(context);
    final title = Text(
      t.hostsTitle,
      overflow: TextOverflow.ellipsis,
      style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800),
    );
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth - 56;
        final twoRows = width < 760;
        final iconsOnly = width < 520;
        final actions = [
          if (_shells.isNotEmpty) _localTerminalButton(),
          IconButton(
            key: const ValueKey('importHosts'),
            tooltip: t.importExportTitle,
            icon: const Icon(Icons.download_rounded),
            onPressed: _import,
          ),
          const SizedBox(width: 8),
          if (iconsOnly)
            IconButton.outlined(
              key: const ValueKey('quickConnect'),
              tooltip: t.quickConnect,
              icon: const Icon(Icons.bolt, size: 18),
              onPressed: _quickConnect,
            )
          else
            OutlinedButton.icon(
              key: const ValueKey('quickConnect'),
              icon: const Icon(Icons.bolt, size: 18),
              label: Text(t.quickConnect),
              onPressed: _quickConnect,
            ),
          const SizedBox(width: 10),
          if (iconsOnly)
            IconButton.filled(
              key: const ValueKey('addHost'),
              tooltip: t.addHost,
              icon: const Icon(Icons.add, size: 18),
              onPressed: _addHost,
            )
          else
            FilledButton.icon(
              key: const ValueKey('addHost'),
              icon: const Icon(Icons.add, size: 18),
              label: Text(t.addHost),
              onPressed: _addHost,
            ),
        ];
        return Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(28, 24, 28, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (twoRows) ...[
                Row(
                  children: [
                    Expanded(child: title),
                    ...actions,
                  ],
                ),
                const SizedBox(height: 12),
                _searchField(context),
              ] else
                Row(
                  children: [
                    title,
                    const SizedBox(width: 24),
                    SizedBox(width: 340, child: _searchField(context)),
                    const Spacer(),
                    ...actions,
                  ],
                ),
              const SizedBox(height: 10),
              SizedBox(
                height: 40,
                child: _selected.isEmpty
                    ? _viewBar(context, iconsOnly: iconsOnly)
                    : _selectionBar(context, iconsOnly: width < 900),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _viewBar(BuildContext context, {required bool iconsOnly}) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final asList = vault.preferences.hostsAsList ?? false;
    Widget button(String key, IconData icon, String label, VoidCallback run) => iconsOnly
        ? IconButton(
            key: ValueKey(key),
            tooltip: label,
            icon: Icon(icon, size: 19, color: c.muted),
            onPressed: run,
          )
        : TextButton.icon(
            key: ValueKey(key),
            style: TextButton.styleFrom(foregroundColor: c.muted),
            icon: Icon(icon, size: 18),
            label: Text(label),
            onPressed: run,
          );
    return Row(
      children: [
        button('newGroup', Icons.create_new_folder_outlined, t.newGroup, _newGroup),
        button('filterTags', Icons.sell_outlined, t.tagsLabel, _showTags),
        const Spacer(),
        PopupMenuButton<HostSort>(
          key: const ValueKey('sortHosts'),
          tooltip: t.sortHosts,
          icon: Icon(Icons.sort_rounded, size: 20, color: c.muted),
          onSelected: _sortBy,
          itemBuilder: (_) => _sortItems(t),
        ),
        IconButton(
          key: const ValueKey('hostsView'),
          tooltip: asList ? t.showAsGrid : t.showAsList,
          icon: Icon(asList ? Icons.grid_view_rounded : Icons.view_list_rounded, size: 20, color: c.muted),
          onPressed: () => _setPreferences(vault.preferences.copyWith(hostsAsList: !asList)),
        ),
      ],
    );
  }

  void _sortBy(HostSort sort) => _setPreferences(vault.preferences.copyWith(hostSort: sort));

  List<PopupMenuEntry<HostSort>> _sortItems(AppLocalizations t) => [
    for (final sort in HostSort.values)
      CheckedPopupMenuItem(
        key: ValueKey('sort-${sort.name}'),
        value: sort,
        checked: sort == (vault.preferences.hostSort ?? HostSort.name),
        child: Text(switch (sort) {
          HostSort.name => t.sortHostsByName,
          HostSort.lastUsed => t.sortHostsByLastUsed,
          HostSort.added => t.sortHostsByAdded,
        }),
      ),
  ];

  Future<void> _newGroup() => createGroupWithDialog(context, vault);

  Future<void> _showTags() =>
      showTagsDialog(context, vault, selected: _filterTags, onChanged: (tags) => setState(() => _filterTags = tags));

  Widget _selectionBar(BuildContext context, {required bool iconsOnly}) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    Widget action(String key, IconData icon, String label, VoidCallback run, {Color? color}) => iconsOnly
        ? IconButton(
            key: ValueKey(key),
            tooltip: label,
            icon: Icon(icon, size: 21, color: color ?? c.brand),
            onPressed: run,
          )
        : TextButton.icon(
            key: ValueKey(key),
            style: TextButton.styleFrom(foregroundColor: color ?? c.brand),
            icon: Icon(icon, size: 18),
            label: Text(label),
            onPressed: run,
          );
    return Row(
      key: const ValueKey('selectionBar'),
      children: [
        IconButton(
          key: const ValueKey('clearSelection'),
          tooltip: t.clearSelection,
          icon: Icon(Icons.close_rounded, size: 20, color: c.muted),
          onPressed: _clearSelection,
        ),
        Expanded(
          child: Text(
            t.selectedCount(_selected.length),
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
        action('connectSelected', Icons.play_arrow_rounded, t.connectButton, () => _connectAll(_selectedHosts)),
        action(
          'moveSelected',
          Icons.drive_file_move_outlined,
          t.moveToGroup,
          () => moveHostsWithDialog(context, vault, _selectedHosts),
        ),
        action('tagSelected', Icons.sell_outlined, t.addTags, () => addTagsWithDialog(context, vault, _selectedHosts)),
        action(
          'signInSelected',
          Icons.key_rounded,
          t.setSignIn,
          () => setSignInWithDialog(context, vault, _selectedHosts),
        ),
        if (!iconsOnly || widget.desktop)
          action('duplicateSelected', Icons.copy_rounded, t.duplicateAction, () => _duplicate(_selectedHosts)),
        if (!iconsOnly || widget.desktop)
          action('deleteSelected', Icons.delete_outline_rounded, t.deleteAction, _deleteSelected, color: c.danger)
        else
          PopupMenuButton<VoidCallback>(
            key: const ValueKey('moreSelected'),
            tooltip: t.moreActions,
            onSelected: (run) => run(),
            itemBuilder: (_) => [
              PopupMenuItem(
                key: const ValueKey('selectAll'),
                value: () => setState(() => _selected = {for (final host in _visibleHosts()) host.id}),
                child: Text(t.selectAll),
              ),
              PopupMenuItem(
                key: const ValueKey('duplicateSelected'),
                value: () => _duplicate(_selectedHosts),
                child: Text(t.duplicateAction),
              ),
              PopupMenuItem(
                key: const ValueKey('deleteSelected'),
                value: _deleteSelected,
                child: Text(t.deleteAction, style: TextStyle(color: c.danger)),
              ),
            ],
          ),
      ],
    );
  }

  Widget _phoneSearch(BuildContext context) {
    final t = AppLocalizations.of(context);
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 6, 8),
      child: Row(
        children: [
          Expanded(child: _searchField(context)),
          if (_shells.isNotEmpty) _localTerminalButton(),
          PopupMenuButton<HostSort>(
            key: const ValueKey('sortHosts'),
            tooltip: t.sortHosts,
            icon: const Icon(Icons.sort_rounded),
            onSelected: _sortBy,
            itemBuilder: (_) => _sortItems(t),
          ),
          PopupMenuButton<VoidCallback>(
            key: const ValueKey('hostsMenu'),
            tooltip: t.moreActions,
            onSelected: (run) => run(),
            itemBuilder: (_) => [
              PopupMenuItem(key: const ValueKey('newGroup'), value: _newGroup, child: Text(t.newGroup)),
              PopupMenuItem(key: const ValueKey('filterTags'), value: _showTags, child: Text(t.tagsLabel)),
              PopupMenuItem(key: const ValueKey('importHosts'), value: _import, child: Text(t.importExportTitle)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _phoneAdding(BuildContext context) {
    final t = AppLocalizations.of(context);
    return Row(
      children: [
        Expanded(
          child: FilledButton.icon(
            key: const ValueKey('addHost'),
            icon: const Icon(Icons.add),
            label: Text(t.addHost),
            onPressed: _addHost,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: OutlinedButton.icon(
            key: const ValueKey('quickConnect'),
            style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8)),
            icon: const Icon(Icons.bolt),
            label: Text(t.quickConnect, maxLines: 1, overflow: TextOverflow.ellipsis),
            onPressed: _quickConnect,
          ),
        ),
      ],
    );
  }

  void _import() => showImportHosts(context, vault);

  Widget _hostLines(BuildContext context, {required EdgeInsetsGeometry padding, required List<Widget> above}) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final list = _hostList();
    final quick = _quickTarget();
    final markedId = switch (_marked) {
      HostEntry(:final id) => id,
      _ => null,
    };
    final quickFirst = quick != null && (!quick.mayBeSearch || list.isEmpty);
    final groups = [..._shownGroups(list), if (_dragging && !list.byGroup.containsKey('')) ''];
    final asCards = widget.desktop && !(vault.preferences.hostsAsList ?? false);
    final nothing = vault.hosts.isEmpty
        ? t.noHostsYet
        : list.isEmpty
        ? t.noHostsMatch
        : null;
    return LayoutBuilder(
      builder: (context, box) {
        const gap = 12.0;
        final width = box.maxWidth - padding.horizontal;
        final columns = asCards ? ((width + gap) / (280 + gap)).floor().clamp(1, 6) : 1;
        final lines = <Widget Function()>[
          for (final widget in above) () => widget,
          if (quickFirst) () => _quickTile(context, quick),
          if (nothing != null && (quick == null || vault.hosts.isEmpty))
            () => Padding(
              padding: const EdgeInsets.only(top: 24, bottom: 12),
              child: Text(nothing, style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: c.muted, height: 1.5)),
            ),
          if (vault.hosts.isEmpty)
            () => Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton.icon(
                key: const ValueKey('importFirstHosts'),
                icon: const Icon(Icons.download_rounded, size: 18),
                label: Text(t.firstStepsImport),
                onPressed: _import,
              ),
            ),
          for (final group in groups) ...[
            () => _dropsInto(group, _groupHeader(context, group, list)),
            if (!_filtered && _hostsShown(group))
              for (final link in cloudLinksOfGroup(vault, group)) () => CloudGroupLine(vault: vault, link: link),
            if (_hostsShown(group))
              for (var i = 0; i < list.hostsIn(group).length; i += columns)
                () => _dropsInto(
                  group,
                  asCards
                      ? _cards(list.hostsIn(group), i, columns, gap, markedId)
                      : _rowInList(list.hostsIn(group), i, markedId),
                ),
          ],
          if (quick != null && !quickFirst) () => _quickTile(context, quick),
        ];
        return ListView.builder(
          key: _listKey,
          controller: _scroll,
          padding: padding,
          itemCount: lines.length,
          itemBuilder: (_, i) => lines[i](),
        );
      },
    );
  }

  Widget _cards(List<HostEntry> hosts, int first, int columns, double gap, String? markedId) => Padding(
    padding: EdgeInsets.only(bottom: gap),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = first; i < first + columns; i++) ...[
          if (i > first) SizedBox(width: gap),
          Expanded(child: i < hosts.length ? _hostCard(hosts[i], HostCardShape.card, markedId) : const SizedBox()),
        ],
      ],
    ),
  );

  Widget _rowInList(List<HostEntry> hosts, int i, String? markedId) {
    final c = context.colors;
    const round = Radius.circular(12);
    final border = BorderSide(color: c.line);
    return Container(
      clipBehavior: Clip.antiAlias,
      foregroundDecoration: BoxDecoration(
        border: Border(bottom: border, left: border, right: border, top: i == 0 ? border : BorderSide.none),
        borderRadius: _roundedEnds(first: i == 0, last: i == hosts.length - 1, round: round),
      ),
      decoration: BoxDecoration(
        color: c.raised,
        borderRadius: _roundedEnds(first: i == 0, last: i == hosts.length - 1, round: round),
      ),
      child: _hostCard(hosts[i], HostCardShape.row, markedId),
    );
  }

  static BorderRadius? _roundedEnds({required bool first, required bool last, required Radius round}) => !first && !last
      ? null
      : BorderRadius.vertical(top: first ? round : Radius.zero, bottom: last ? round : Radius.zero);

  Widget _hostCard(HostEntry host, HostCardShape shape, String? markedId) => ScrollIntoView(
    when: markedId == host.id,
    child: HostCard(
      vault: vault,
      host: host,
      shape: shape,
      selected: _selected.contains(host.id),
      open: _panel?.host?.id == host.id || markedId == host.id,
      activeTags: _filterTags,
      files: widget.onFiles != null,
      onTap: () => _tap(host),
      onLongPress: () => _toggle(host),
      onAction: (action) => _onAction(action, host),
      onTag: widget.desktop ? _toggleTag : null,
      dragged: widget.desktop ? () => _selected.contains(host.id) ? _selectedHosts : [host] : null,
      onDragUpdate: _dragTo,
      onDragEnd: _endDrag,
    ),
  );

  void _dragTo(Offset position) {
    final box = _listKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    const edge = 48.0;
    final y = box.globalToLocal(position).dy;
    _scrollStep = y < edge
        ? -12
        : y > box.size.height - edge
        ? 12
        : 0;
    if (_dragging) return;
    setState(() => _dragging = true);
    _dragScroll = Timer.periodic(const Duration(milliseconds: 16), (_) {
      if (_scrollStep == 0 || !_scroll.hasClients) return;
      _scroll.jumpTo((_scroll.offset + _scrollStep).clamp(0, _scroll.position.maxScrollExtent));
    });
  }

  void _endDrag() {
    _dragScroll?.cancel();
    if (!mounted) return;
    setState(() {
      _dragging = false;
      _dropGroup = null;
    });
  }

  Widget _dropsInto(String group, Widget child) => !widget.desktop
      ? child
      : DragTarget<DraggedHosts>(
          onWillAcceptWithDetails: (d) {
            final accepts = d.data.hosts.any((h) => canonicalGroup(h.group) != group);
            if (_dropGroup != group) setState(() => _dropGroup = group);
            return accepts;
          },
          onAcceptWithDetails: (d) {
            moveHosts(context, vault, d.data.hosts, group);
            _clearSelection();
          },
          builder: (_, _, _) => child,
        );

  Widget _groupHeader(BuildContext context, String group, HostList list) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final name = group.isEmpty ? t.ungrouped : leafOf(group);
    final count = list.countUnder(group);
    final settings = vault.groupNamed(group)?.hasSettings ?? false;
    final collapsed = _collapsed.contains(group);
    final droppable = _dragging && _dropGroup == group;
    return Container(
      key: ValueKey('group-$group'),
      margin: EdgeInsetsDirectional.only(top: 10, bottom: 4, start: depthOf(group) * (widget.desktop ? 22.0 : 14.0)),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        color: droppable ? c.brand.withValues(alpha: 0.16) : null,
        border: Border.all(color: droppable ? c.brand : Colors.transparent),
      ),
      child: Row(
        children: [
          IconButton(
            key: ValueKey('folderToggle-$group'),
            tooltip: collapsed ? t.expandFolder : t.collapseFolder,
            visualDensity: VisualDensity.compact,
            icon: Icon(
              collapsed ? Icons.chevron_right_rounded : Icons.expand_more_rounded,
              size: 20,
              color: c.muted,
              textDirection: Directionality.of(context),
            ),
            onPressed: () => _toggleFolder(group),
          ),
          if (widget.desktop) ...[
            Flexible(
              child: Text(
                name,
                overflow: TextOverflow.ellipsis,
                style: text.titleSmall?.copyWith(color: c.muted, fontWeight: FontWeight.w700),
              ),
            ),
            const SizedBox(width: 8),
            Text('$count', style: text.labelMedium?.copyWith(color: c.muted)),
          ] else
            Expanded(
              child: Text(
                '$name  $count',
                overflow: TextOverflow.ellipsis,
                style: text.labelLarge?.copyWith(color: c.muted, fontWeight: FontWeight.w700),
              ),
            ),
          if (group.isNotEmpty) ...[
            const SizedBox(width: 4),
            IconButton(
              key: ValueKey('openFolder-$group'),
              tooltip: t.openFolderHosts,
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.playlist_play_rounded, size: 20, color: c.muted),
              onPressed: count == 0 ? null : () => _connectAll(list.hostsUnder(group)),
            ),
            IconButton(
              key: ValueKey('groupSettings-$group'),
              tooltip: t.groupSettings,
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.tune_rounded, size: 18, color: settings ? c.brand : c.muted),
              onPressed: () => _open(_Panel(group: group)),
            ),
            _groupMenu(t, group),
          ],
        ],
      ),
    );
  }

  Widget _groupMenu(AppLocalizations t, String group) => PopupMenuButton<VoidCallback>(
    key: ValueKey('groupMenu-$group'),
    tooltip: t.moreActions,
    iconSize: 18,
    iconColor: context.colors.muted,
    onSelected: (run) => run(),
    itemBuilder: (_) => [
      PopupMenuItem(
        key: const ValueKey('groupAddHost'),
        value: () => _addHost(group: group),
        child: Text(t.addHostHere),
      ),
      PopupMenuItem(
        key: const ValueKey('groupAddGroup'),
        value: () => createGroupWithDialog(context, vault, parent: group),
        child: Text(t.newSubgroup),
      ),
      const PopupMenuDivider(),
      PopupMenuItem(
        key: const ValueKey('groupRename'),
        value: () => _changeGroup(() => renameGroupWithDialog(context, vault, group)),
        child: Text(t.renameAction),
      ),
      PopupMenuItem(
        key: const ValueKey('groupMove'),
        value: () => _changeGroup(() => moveGroupWithDialog(context, vault, group)),
        child: Text(t.moveAction),
      ),
      PopupMenuItem(
        key: const ValueKey('groupDelete'),
        value: () => _changeGroup(() => deleteGroupWithDialog(context, vault, group)),
        child: Text(t.deleteAction),
      ),
    ],
  );

  Future<void> _changeGroup(Future<Object?> Function() change) async {
    if (_panel?.group != null) {
      if (!await _guard.mayLeave() || !mounted) return;
      _closePanel();
    }
    await change();
  }
}

class _PanelEntrance extends StatelessWidget {
  const _PanelEntrance({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: 1),
    duration: const Duration(milliseconds: 180),
    curve: Curves.easeOutCubic,
    child: child,
    builder: (context, v, child) => ClipRect(
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        widthFactor: v,
        child: Opacity(opacity: v, child: child),
      ),
    ),
  );
}
