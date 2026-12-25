import 'dart:math';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';
import '../local/local_shell.dart';
import '../settings/device_settings.dart';
import '../ssh/quick_target.dart';
import '../ssh/ssh_connector.dart';
import '../theme.dart';
import '../vault/groups.dart';
import '../vault/host_folders.dart';
import '../vault/host_list.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'cloud_group_line.dart';
import 'connect_host.dart';
import 'editor_panel.dart';
import 'group_dialogs.dart';
import 'group_editor_page.dart';
import 'host_actions.dart';
import 'host_card.dart';
import 'host_editor_page.dart';
import 'import_hosts.dart';
import 'item_selection.dart';
import 'local_shells.dart';
import 'mouse_drag.dart';
import 'quick_connect.dart';
import 'scroll_into_view.dart';
import 'tags.dart';
import 'workspace_chip.dart';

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
    this.onLogs,
    this.onOpenWorkspace,
    this.settings,
    this.onConnectAll,
    this.onOpenSideBySide,
    this.onQuickFiles,
    this.connected,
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
  final ValueChanged<HostEntry>? onLogs;
  final ValueChanged<WorkspaceEntry>? onOpenWorkspace;
  final DeviceSettingsStore? settings;
  final ValueChanged<List<HostEntry>>? onConnectAll;
  final Future<bool> Function(List<HostEntry> hosts)? onOpenSideBySide;
  final ValueChanged<ConnectionTarget>? onQuickFiles;
  final ValueListenable<Set<String>>? connected;

  @override
  State<HostsPage> createState() => _HostsPageState();
}

class DraggedGroup {
  const DraggedGroup(this.path);

  final String path;
}

class _HostsPageState extends State<HostsPage> with ItemSelection, EditorPanel {
  final _search = TextEditingController();
  final _dragScroll = DragScroll();
  final _doubleClick = DoubleClick();

  var _filterTags = const <String>{};
  bool _dragging = false;
  String? _dropGroup;
  int _highlighted = 0;

  Vault get vault => widget.vault;

  late final _found = localTerminalsSupported ? findLocalShells() : const <LocalShell>[];

  List<LocalShell> get _shells => switch (widget.localShells ?? _found) {
    [] => const [],
    final found => shellsFor(widget.settings?.value ?? const DeviceSettings(), found),
  };

  Set<String> get _collapsed => foldedGroups(vault).toSet();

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
      if (selected.contains(host.id)) host,
  ];

  @override
  bool get selectsWithKeyboard => widget.desktop;

  @override
  bool get editsInPanel => widget.desktop;

  @override
  List<String> get shownIds => [for (final host in _visibleHosts()) host.id];

  @override
  void initState() {
    super.initState();
    if (widget.desktop && unfinishedHost(vault) != null) {
      final id = unfinishedHost(vault)!.id;
      showEditorFirst(id, _hostEditor(host: vault.entry<HostEntry>(id)));
    }
  }

  @override
  void dispose() {
    _dragScroll.dispose();
    _search.dispose();
    super.dispose();
  }

  void _tap(HostEntry host) {
    final waitsForDouble = widget.desktop && (vault.preferences.connectOnDoubleClick ?? false);
    final withEnter = HardwareKeyboard.instance.isLogicalKeyPressed(LogicalKeyboardKey.enter);
    if (tapSelects(host.id, addsToSelection: !waitsForDouble)) return;
    if (waitsForDouble && !withEnter && !_doubleClick.completes(host.id)) return selectOnly(host.id);
    if (waitsForDouble) clearSelection();
    _connect(host);
  }

  Future<void> _connect(HostEntry host, {ConnectionProtocol? protocol}) async {
    final target = await connectionTargetFor(context, vault, host, protocol: protocol);
    if (target != null) widget.onConnect(target);
  }

  Future<void> _connectAll(List<HostEntry> hosts) async {
    if (hosts.isEmpty || !await _confirmOpening(hosts.length) || !mounted) return;
    widget.onConnectAll!(hosts);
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

  void _openSideBySide(List<HostEntry> hosts) async {
    if (!await _confirmOpening(hosts.length) || !mounted) return;
    if (await widget.onOpenSideBySide!(hosts) && mounted) clearSelection();
  }

  EditorBuilder _hostEditor({HostEntry? host, HostEntry? template}) =>
      ({onDone, guard}) => HostEditorPage(vault: vault, host: host, template: template, onDone: onDone, guard: guard);

  Future<void> _edit(HostEntry host) => openEditor(host.id, _hostEditor(host: host));

  void _addHost({String group = ''}) => openEditor(
    '',
    _hostEditor(
      template: group.isEmpty ? null : HostEntry(id: vault.newId(), name: '', group: group, host: '', username: ''),
    ),
  );

  Future<void> _editGroup(String group) => openEditor(
    _groupId(group),
    ({onDone, guard}) => GroupEditorPage(vault: vault, name: group, onDone: onDone, guard: guard),
  );

  static String _groupId(String group) => 'group:$group';

  Future<void> _duplicate(List<HostEntry> hosts) async {
    final copies = await duplicateHosts(context, vault, hosts);
    if (!mounted) return;
    if (copies.length == 1) {
      await _edit(copies.single);
    } else {
      select([for (final copy in copies) copy.id]);
    }
  }

  @override
  Future<void> deleteSelected() async {
    if (_selectedUnsaved.isNotEmpty) return;
    if (await deleteHosts(context, vault, _selectedHosts) && mounted) clearSelection();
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
      case HostAction.logs:
        widget.onLogs?.call(host);
      case HostAction.edit:
        await _edit(host);
      case HostAction.select:
        toggleSelected(host.id);
      case HostAction.move:
        await moveHostsWithDialog(context, vault, [host]);
      case HostAction.duplicate:
        await _duplicate([host]);
      case HostAction.homeScreen:
        await addHostToHomeScreen(context, host);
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

  void _toggleFolder(String path) => foldGroup(vault, path, folded: !_collapsed.contains(path));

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
    if (_dragScroll.controller.hasClients) _dragScroll.controller.jumpTo(0);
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

  static const _recentShown = 10;

  Map<String, HostEntry> _recent() {
    final hosts = <String, HostEntry>{};
    final addresses = <String>{};
    for (final entry in vault.history) {
      if (hosts.length == _recentShown) break;
      if (vault.entry<HostEntry>(entry.hostId) == null &&
          !addresses.add('${entry.protocol?.name} ${entry.agentId} ${entry.label}')) {
        continue;
      }
      final host = hostOfConnection(vault, entry);
      if (host != null) hosts.putIfAbsent(_isSaved(host) ? host.id : _unsavedId(host), () => host);
    }
    return hosts;
  }

  bool _isSaved(HostEntry host) => vault.entry<HostEntry>(host.id) != null;

  static String _unsavedId(HostEntry host) => 'unsaved:${host.protocol.name}:${host.label}';

  List<HostEntry> get _selectedUnsaved => [
    if (selected.any((id) => vault.entry<HostEntry>(id) == null))
      for (final MapEntry(key: id, value: host) in _recent().entries)
        if (!_isSaved(host) && selected.contains(id)) host,
  ];

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([vault, widget.settings]),
    builder: (context, _) {
      final recent = _recent();
      forgetMissing((id) => vault.entry<HostEntry>(id) != null || recent.containsKey(id));
      return endsSelectionFirst(widget.desktop ? besideEditor(_desktop(context)) : _phone(context));
    },
  );

  Widget _desktop(BuildContext context) => Column(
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
          if (selecting)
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
              WorkspaceChip(vault: vault, workspace: workspace, onOpen: () => widget.onOpenWorkspace?.call(workspace)),
          ],
        ),
      ],
      if (recent.isNotEmpty) ...[
        title(t.recentTitle),
        if (widget.desktop)
          Wrap(spacing: 8, runSpacing: 8, children: _recentChips(context, recent))
        else
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            clipBehavior: Clip.none,
            child: Row(spacing: 8, children: _recentChips(context, recent)),
          ),
      ],
    ];
  }

  List<Widget> _recentChips(BuildContext context, Map<String, HostEntry> recent) => [
    for (final MapEntry(key: id, value: host) in recent.entries)
      GestureDetector(
        onLongPress: () => toggleSelected(id),
        child: InputChip(
          key: ValueKey('recent-$id'),
          avatar: Icon(Icons.history_rounded, size: 18, color: context.colors.brand),
          showCheckmark: false,
          selected: selected.contains(id),
          label: _isSaved(host) ? Text(host.name) : Text(host.label, textDirection: TextDirection.ltr),
          onPressed: () {
            if (!tapSelects(id)) _connect(host);
          },
        ),
      ),
  ];

  Widget _localTerminalButton() => LocalTerminalButton(shells: _shells, onOpen: widget.onConnect);

  void _quickConnect() => showQuickConnect(
    context,
    vault,
    asDialog: widget.desktop,
    onConnect: widget.onConnect,
    onFiles: widget.onQuickFiles,
  );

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
              style: IconButton.styleFrom(
                backgroundColor: context.colors.brand,
                foregroundColor: context.colors.brandContrast,
              ),
              icon: const Icon(Icons.add_rounded, size: 20),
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
                child: !selecting
                    ? _viewBar(context, iconsOnly: iconsOnly)
                    : _selectionBar(context, iconsOnly: width < 1180),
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
    final unsaved = _selectedUnsaved;
    final opened = [..._selectedHosts, ...unsaved];
    final duplicate = SelectionAction(
      'duplicateSelected',
      Icons.copy_rounded,
      t.duplicateAction,
      () => _duplicate(_selectedHosts),
    );
    final delete = SelectionAction(
      'deleteSelected',
      Icons.delete_outline_rounded,
      t.deleteAction,
      deleteSelected,
      danger: true,
    );
    return SelectionBar(
      count: selected.length,
      onClear: clearSelection,
      iconsOnly: iconsOnly,
      actions: [
        SelectionAction('connectSelected', Icons.play_arrow_rounded, t.connectButton, () => _connectAll(opened)),
        if (widget.desktop && widget.onOpenSideBySide != null && selected.length > 1)
          SelectionAction(
            'openSideBySide',
            Icons.vertical_split_outlined,
            t.openSideBySide,
            () => _openSideBySide(opened),
          ),
        if (unsaved.isEmpty) ...[
          SelectionAction(
            'moveSelected',
            Icons.drive_file_move_outlined,
            t.moveToGroup,
            () => moveHostsWithDialog(context, vault, _selectedHosts),
          ),
          SelectionAction(
            'tagSelected',
            Icons.sell_outlined,
            t.addTags,
            () => addTagsWithDialog(context, vault, _selectedHosts),
          ),
          SelectionAction(
            'signInSelected',
            Icons.key_rounded,
            t.setSignIn,
            () => setSignInWithDialog(context, vault, _selectedHosts),
          ),
          if (widget.desktop) ...[duplicate, delete],
        ],
      ],
      more: [
        if (!widget.desktop) ...[
          SelectionAction('selectAll', Icons.select_all_rounded, t.selectAll, selectAll),
          if (unsaved.isEmpty) ...[duplicate, delete],
        ],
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
        final gap = context.shape.cardGap;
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
          key: _dragScroll.listKey,
          controller: _dragScroll.controller,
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
    final round = Radius.circular(context.shape.cardRadius);
    final border = BorderSide(color: c.line);
    final framed = c.cardLine == c.line;
    final last = i == hosts.length - 1;
    return Container(
      clipBehavior: Clip.antiAlias,
      foregroundDecoration: framed
          ? BoxDecoration(
              border: Border(bottom: border, left: border, right: border, top: i == 0 ? border : BorderSide.none),
              borderRadius: _roundedEnds(first: i == 0, last: last, round: round),
            )
          : BoxDecoration(border: last ? null : Border(bottom: border)),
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
      selected: selected.contains(host.id),
      open: idInPanel == host.id || markedId == host.id,
      connected: widget.connected,
      activeTags: _filterTags,
      files: widget.onFiles != null,
      logs: widget.onLogs != null,
      onTap: () => _tap(host),
      onLongPress: () => toggleSelected(host.id),
      onAction: (action) => _onAction(action, host),
      onTag: widget.desktop ? _toggleTag : null,
      dragged: widget.desktop ? () => selected.contains(host.id) ? _selectedHosts : [host] : null,
      onDragUpdate: _dragTo,
      onDragEnd: _endDrag,
    ),
  );

  void _dragTo(Offset position) {
    _dragScroll.follow(position);
    if (!_dragging) setState(() => _dragging = true);
  }

  void _endDrag() {
    _dragScroll.stop();
    if (!mounted) return;
    setState(() {
      _dragging = false;
      _dropGroup = null;
    });
  }

  bool _accepts(Object dragged, String group) => switch (dragged) {
    DraggedHosts(:final hosts) => hosts.any((h) => canonicalGroup(h.group) != group),
    DraggedGroup(:final path) => canMoveGroup(vault, path, group),
    _ => false,
  };

  Future<void> _drop(Object dragged, String group) async {
    switch (dragged) {
      case DraggedHosts(:final hosts):
        moveHosts(context, vault, hosts, group);
        clearSelection();
      case DraggedGroup(:final path):
        await _changeGroup(() => dropGroup(context, vault, path, group));
    }
  }

  Widget _dropsInto(String group, Widget child) => !widget.desktop
      ? child
      : DragTarget<Object>(
          onWillAcceptWithDetails: (d) {
            final accepts = _accepts(d.data, group);
            final lit = accepts || d.data is DraggedHosts ? group : null;
            if (_dropGroup != lit) setState(() => _dropGroup = lit);
            return accepts;
          },
          onAcceptWithDetails: (d) => _drop(d.data, group),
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
    final header = Container(
      key: ValueKey('group-$group'),
      margin: EdgeInsetsDirectional.only(
        top: context.shape.groupGap,
        bottom: 4,
        start: depthOf(group) * (widget.desktop ? 22.0 : 14.0),
      ),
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
                style: text.titleSmall?.copyWith(color: c.groupInk, fontWeight: FontWeight.w700),
              ),
            ),
            const SizedBox(width: 8),
            Text('$count', style: text.labelMedium?.copyWith(color: c.muted)),
          ] else
            Expanded(
              child: Text(
                '$name  $count',
                overflow: TextOverflow.ellipsis,
                style: text.labelLarge?.copyWith(color: c.groupInk, fontWeight: FontWeight.w700),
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
              onPressed: () => _editGroup(group),
            ),
            _groupMenu(t, group),
          ],
        ],
      ),
    );
    if (!widget.desktop || group.isEmpty) return header;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onSecondaryTapUp: (tap) => _groupMenuAt(tap.globalPosition, group, list.hostsUnder(group)),
      child: MouseDrag(
        data: DraggedGroup(group),
        icon: Icons.folder_outlined,
        label: name,
        onMove: _dragTo,
        onEnd: _endDrag,
        child: header,
      ),
    );
  }

  Future<void> _groupMenuAt(Offset at, String group, List<HostEntry> hosts) async {
    final t = AppLocalizations.of(context);
    final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
    final run = await showMenu<VoidCallback>(
      context: context,
      position: RelativeRect.fromRect(at & const Size(1, 1), Offset.zero & overlay.size),
      items: [
        PopupMenuItem(
          key: const ValueKey('groupOpenAll'),
          enabled: hosts.isNotEmpty,
          value: () => _connectAll(hosts),
          child: Text(t.openFolderHosts),
        ),
        PopupMenuItem(key: const ValueKey('groupEdit'), value: () => _editGroup(group), child: Text(t.groupSettings)),
        ..._groupActions(t, group),
      ],
    );
    run?.call();
  }

  Widget _groupMenu(AppLocalizations t, String group) => PopupMenuButton<VoidCallback>(
    key: ValueKey('groupMenu-$group'),
    tooltip: t.moreActions,
    iconSize: 18,
    iconColor: context.colors.muted,
    onSelected: (run) => run(),
    itemBuilder: (_) => _groupActions(t, group),
  );

  List<PopupMenuEntry<VoidCallback>> _groupActions(AppLocalizations t, String group) => [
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
  ];

  Future<void> _changeGroup(Future<Object?> Function() change) async {
    if (idInPanel?.startsWith(_groupId('')) ?? false) {
      if (!await leaveEditor()) return;
    }
    await change();
  }
}
