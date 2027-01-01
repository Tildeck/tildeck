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
import '../vault/shown_vaults.dart';
import '../vault/vault.dart';
import 'action_menu.dart';
import 'cloud_accounts.dart';
import 'cloud_group_line.dart';
import 'connect_host.dart';
import 'copy_to_vault.dart';
import 'move_to_vault.dart';
import 'editor_panel.dart';
import 'group_dialogs.dart';
import 'group_editor_page.dart';
import 'host_actions.dart';
import 'host_card.dart';
import 'host_editor_page.dart';
import 'import_hosts.dart';
import 'grouped_list.dart';
import 'item_selection.dart';
import 'local_shells.dart';
import 'mouse_drag.dart';
import 'quick_connect.dart';
import 'scroll_into_view.dart';
import 'tags.dart';
import 'vault_switcher.dart';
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
    this.desktop = false,
    this.onFiles,
    this.onLogs,
    this.onOpenWorkspace,
    this.settings,
    this.onConnectAll,
    this.onOpenSideBySide,
    this.onQuickFiles,
    this.connected,
    this.notice,
  });

  final PersonalVault vault;
  final void Function(ConnectionTarget target) onConnect;

  /// The shells for local terminals; null looks for them on the desktop.
  final List<LocalShell>? localShells;

  /// In the desktop layout: the hosts as a grid, edited in a side panel,
  /// and no buttons for what the sidebar has.
  final bool desktop;

  final ValueChanged<HostPlace>? onFiles;
  final ValueChanged<HostPlace>? onLogs;
  final ValueChanged<WorkspaceEntry>? onOpenWorkspace;
  final DeviceSettingsStore? settings;
  final ValueChanged<List<HostPlace>>? onConnectAll;
  final Future<bool> Function(List<HostPlace> hosts)? onOpenSideBySide;
  final ValueChanged<ConnectionTarget>? onQuickFiles;
  final ValueListenable<Set<String>>? connected;
  final Widget? notice;

  @override
  State<HostsPage> createState() => _HostsPageState();
}

class _HostCount extends StatelessWidget {
  const _HostCount(this.count);

  final int count;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final label = AppLocalizations.of(context).hostsCounted(count);
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: Semantics(
        label: label,
        excludeSemantics: true,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(color: c.muted.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(20)),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.dns_outlined, size: 12, color: c.muted),
              const SizedBox(width: 4),
              Text(
                '$count',
                style: TextStyle(color: c.muted, fontSize: 11.5, fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class DraggedGroup {
  const DraggedGroup(this.vault, this.path);

  final Vault vault;
  final String path;
}

class _HostsPageState extends State<HostsPage> with ItemSelection, EditorPanel {
  final _search = TextEditingController();
  final _dragScroll = DragScroll();
  final _doubleClick = DoubleClick();

  var _filterTags = const <String>{};
  bool _dragging = false;
  (Vault, String)? _dropGroup;
  int _highlighted = 0;

  PersonalVault get vault => widget.vault;
  ShownVaults get _shown => ShownVaults.of(vault);

  late final _found = localTerminalsSupported ? findLocalShells() : const <LocalShell>[];

  List<LocalShell> get _shells => switch (widget.localShells ?? _found) {
    [] => const [],
    final found => shellsFor(widget.settings?.value ?? const DeviceSettings(), found),
  };

  String get _query => _search.text;
  bool get _filtered => _query.trim().isNotEmpty || _filterTags.isNotEmpty;

  HostList _hostListOf(Vault place) =>
      HostList.of(place, query: _query, tags: _filterTags, sort: vault.preferences.hostSort ?? HostSort.name);

  List<String> _shownGroups(Vault place, HostList list) {
    final collapsed = foldedGroups(place).toSet();
    return [
      for (final group in list.groups)
        if (_filtered || !headerHidden(group, collapsed)) group,
    ];
  }

  bool _hostsShown(Vault place, String group) => _filtered || !hostsHidden(group, foldedGroups(place).toSet());

  List<HostPlace> _visibleHosts() => [
    for (final place in _shown.all)
      if (_hostListOf(place) case final list)
        for (final group in _shownGroups(place, list))
          if (_hostsShown(place, group))
            for (final host in list.hostsIn(group)) place.at(host),
  ];

  static String _refOf(HostPlace place) => place.vault.refTo(place.host.id);

  List<HostPlace> get _selectedHosts => [
    for (final place in vault.allVaults)
      for (final host in place.hosts)
        if (selected.contains(place.refTo(host.id))) place.at(host),
  ];

  ({Vault vault, List<HostEntry> hosts})? get _changeableSelection {
    final places = _selectedHosts, vaults = {for (final place in places) place.vault};
    if (vaults.length != 1 || !vaults.single.takesChanges) return null;
    return (vault: vaults.single, hosts: [for (final place in places) place.host]);
  }

  @override
  bool get selectsWithKeyboard => widget.desktop;

  @override
  bool get editsInPanel => widget.desktop;

  @override
  List<String> get shownIds => [for (final place in _visibleHosts()) _refOf(place)];

  @override
  void initState() {
    super.initState();
    if (!widget.desktop) return;
    for (final place in vault.allVaults) {
      final id = unfinishedHost(place)?.id;
      if (id == null) continue;
      showEditorFirst(place.refTo(id), _hostEditor(place, host: place.entry<HostEntry>(id)), vault: place);
      return;
    }
  }

  @override
  void dispose() {
    _dragScroll.dispose();
    _search.dispose();
    super.dispose();
  }

  void _tap(HostPlace place) {
    final id = _refOf(place);
    final waitsForDouble = widget.desktop && (vault.preferences.connectOnDoubleClick ?? false);
    final withEnter = HardwareKeyboard.instance.isLogicalKeyPressed(LogicalKeyboardKey.enter);
    if (tapSelects(id, addsToSelection: !waitsForDouble)) return;
    if (waitsForDouble && !withEnter && !_doubleClick.completes(id)) return selectOnly(id);
    if (waitsForDouble) clearSelection();
    _connect(place);
  }

  Future<void> _connect(HostPlace place, {ConnectionProtocol? protocol, bool choosesSignInAgain = false}) async {
    final target = await connectionTargetFor(
      context,
      place.vault,
      place.host,
      protocol: protocol,
      choosesSignInAgain: choosesSignInAgain,
    );
    if (target != null) widget.onConnect(target);
  }

  Future<void> _connectAll(List<HostPlace> hosts) async {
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

  void _openSideBySide(List<HostPlace> hosts) async {
    if (!await _confirmOpening(hosts.length) || !mounted) return;
    if (await widget.onOpenSideBySide!(hosts) && mounted) clearSelection();
  }

  EditorBuilder _hostEditor(Vault place, {HostEntry? host, HostEntry? template}) =>
      ({onDone, guard}) => HostEditorPage(
        vault: place,
        host: host,
        template: template,
        onVault: (chosen) => _addHost(vault: chosen),
        onDone: onDone,
        guard: guard,
      );

  Future<void> _edit(HostPlace place) =>
      openEditor(_refOf(place), _hostEditor(place.vault, host: place.host), vault: place.vault);

  Future<void> _addHost({Vault? vault, String group = ''}) async {
    final place = vault ?? _shown.forNewEntries;
    if (place == null) return;
    await openEditor(
      '',
      _hostEditor(
        place,
        template: group.isEmpty ? null : HostEntry(id: place.newId(), name: '', group: group, host: '', username: ''),
      ),
      vault: place,
    );
  }

  Future<void> _editGroup(Vault place, String group) => openEditor(
    _groupId(group),
    ({onDone, guard}) => GroupEditorPage(vault: place, name: group, onDone: onDone, guard: guard),
    vault: place,
  );

  static String _groupId(String group) => 'group:$group';

  Future<void> _duplicate(Vault place, List<HostEntry> hosts) async {
    final copies = await duplicateHosts(context, place, hosts);
    if (!mounted) return;
    if (copies.length == 1) {
      await _edit(place.at(copies.single));
    } else {
      select([for (final copy in copies) place.refTo(copy.id)]);
    }
  }

  @override
  Future<void> deleteSelected() async {
    if (_selectedUnsaved.isNotEmpty) return;
    if (_changeableSelection case (:final vault, :final hosts)?) {
      if (await deleteHosts(context, vault, hosts) && mounted) clearSelection();
    }
  }

  Future<void> _moveToVault(Vault vault, List<HostEntry> hosts) async {
    if (!await leaveEditor() || !mounted) return;
    if (await moveHostsToVaultWithDialog(context, vault, hosts) && mounted) clearSelection();
  }

  Future<void> _moveGroupToVault(Vault vault, String group) async {
    if (await leaveEditor() && mounted) await moveGroupToVaultWithDialog(context, vault, group);
  }

  Future<void> _onAction(HostAction action, HostPlace place) async {
    final (vault: from, :host) = place;
    switch (action) {
      case HostAction.connect:
        await _connect(place);
      case HostAction.connectSsh:
        await _connect(place, protocol: ConnectionProtocol.ssh);
      case HostAction.connectTelnet:
        await _connect(place, protocol: ConnectionProtocol.telnet);
      case HostAction.files:
        widget.onFiles?.call(place);
      case HostAction.logs:
        widget.onLogs?.call(place);
      case HostAction.ownSignIn:
        await _connect(place, protocol: ConnectionProtocol.ssh, choosesSignInAgain: true);
      case HostAction.edit:
        await _edit(place);
      case HostAction.select:
        toggleSelected(_refOf(place));
      case HostAction.move:
        await moveHostsWithDialog(context, from, [host]);
      case HostAction.duplicate:
        await _duplicate(from, [host]);
      case HostAction.copyToVault:
        await copyToVaultWithDialog(context, from, [host]);
      case HostAction.moveToVault:
        await _moveToVault(from, [host]);
      case HostAction.homeScreen:
        await addHostToHomeScreen(context, place);
      case HostAction.copyCommand:
        await copyForHost(context, sshCommandFor(from, host));
      case HostAction.copyLink:
        await copyForHost(context, sshLinkFor(from, host));
      case HostAction.delete:
        await deleteHosts(context, from, [host]);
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

  void _toggleFolder(Vault place, String path) => foldGroup(place, path, folded: !foldedGroups(place).contains(path));

  void _setPreferences(PreferencesEntry preferences) => vault.put(preferences);

  Future<void> _connectQuickly(QuickTarget target) => _connect(vault.at(quickHost(vault, target)));

  QuickTarget? _quickTarget() {
    final target = QuickTarget.parse(_query);
    if (target == null || !target.mayBeSearch) return target;
    final saved = savedHostAt(vault, target);
    return saved != null && _visibleHosts().any((place) => place.vault == vault && place.host.id == saved.id)
        ? null
        : target;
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
      (found) =>
          found is HostPlace && (found.host.host.toLowerCase() == typed || found.host.name.toLowerCase() == typed),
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
      case final HostPlace place:
        _connect(place);
      case final QuickTarget target:
        _connectQuickly(target);
    }
  }

  List<HostPlace> get _selectedUnsaved => [
    if (selected.any((id) => vault.placeOf(id) == null))
      for (final recent in recentPlaces(vault))
        if (!recent.saved && selected.contains(recent.id)) recent.place,
  ];

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([vault, _shown, widget.settings]),
    builder: (context, _) {
      final recent = recentPlaces(vault);
      forgetMissing((id) => vault.placeOf(id) != null || recent.any((r) => r.id == id));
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
                if (!_filtered) ...[const SizedBox(height: 4), _phoneAdding(context), ..._shortcuts(context)],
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
        controller: _search,
        textAlignVertical: TextAlignVertical.center,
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
      ?widget.notice,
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
    final recent = recentPlaces(vault);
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

  List<Widget> _recentChips(BuildContext context, List<RecentPlace> recent) => [
    for (final (:id, :place, :saved) in recent)
      GestureDetector(
        onLongPress: () => toggleSelected(id),
        child: InputChip(
          key: ValueKey('recent-$id'),
          avatar: Icon(Icons.history_rounded, size: 18, color: context.colors.brand),
          showCheckmark: false,
          selected: selected.contains(id),
          label: saved ? Text(place.host.name) : Text(place.host.label, textDirection: TextDirection.ltr),
          onPressed: () {
            if (!tapSelects(id)) _connect(place);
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
          if (_showsPersonal) ...[
            IconButton(
              key: const ValueKey('importHosts'),
              tooltip: t.importExportTitle,
              icon: const Icon(Icons.download_rounded),
              onPressed: _import,
            ),
            const SizedBox(width: 8),
          ] else if (_linkCloud case final linkCloud?) ...[
            IconButton(
              key: const ValueKey('linkCloud'),
              tooltip: t.importCloud,
              icon: const Icon(Icons.cloud_outlined),
              onPressed: linkCloud,
            ),
            const SizedBox(width: 8),
          ],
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
              onPressed: _onAdd,
            )
          else
            FilledButton.icon(
              key: const ValueKey('addHost'),
              icon: const Icon(Icons.add, size: 18),
              label: Text(t.addHost),
              onPressed: _onAdd,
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
    Widget button(String key, IconData icon, String label, VoidCallback? run) => iconsOnly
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
        button('newGroup', Icons.create_new_folder_outlined, t.newGroup, _onNewGroup),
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

  VoidCallback? get _onAdd => _shown.forNewEntries == null ? null : _addHost;

  VoidCallback? get _onNewGroup => switch (_shown.forNewEntries) {
    final place? => () => createGroupWithDialog(context, place),
    null => null,
  };

  Future<void> _showTags() => showTagsDialog(
    context,
    _shown.all,
    selected: _filterTags,
    onChanged: (tags) => setState(() => _filterTags = tags),
  );

  Widget _selectionBar(BuildContext context, {required bool iconsOnly}) {
    final t = AppLocalizations.of(context);
    final unsaved = _selectedUnsaved;
    final opened = [..._selectedHosts, ...unsaved];
    final changeable = unsaved.isEmpty ? _changeableSelection : null;
    final duplicate = SelectionAction(
      'duplicateSelected',
      Icons.copy_rounded,
      t.duplicateAction,
      () => _duplicate(changeable!.vault, changeable.hosts),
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
        if (changeable case (:final vault, :final hosts)?) ...[
          SelectionAction(
            'moveSelected',
            Icons.drive_file_move_outlined,
            t.moveToGroup,
            () => moveHostsWithDialog(context, vault, hosts),
          ),
          SelectionAction(
            'tagSelected',
            Icons.sell_outlined,
            t.addTags,
            () => addTagsWithDialog(context, vault, hosts),
          ),
          SelectionAction(
            'signInSelected',
            Icons.key_rounded,
            t.setSignIn,
            () => setSignInWithDialog(context, vault, hosts),
          ),
          if (widget.desktop) ...[duplicate, delete],
        ],
      ],
      more: [
        if (!widget.desktop) ...[
          SelectionAction('selectAll', Icons.select_all_rounded, t.selectAll, selectAll),
          if (changeable != null) ...[duplicate, delete],
        ],
        if (changeable case (:final vault, :final hosts)? when mayCopyFrom(vault)) ...[
          SelectionAction(
            'copyToVaultSelected',
            Icons.content_copy_rounded,
            t.copyToVault,
            () => copyToVaultWithDialog(context, vault, hosts),
          ),
          SelectionAction('moveToVaultSelected', moveToVaultIcon, t.moveToVault, () => _moveToVault(vault, hosts)),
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
          ActionMenuButton<HostSort>(
            key: const ValueKey('sortHosts'),
            tooltip: t.sortHosts,
            icon: const Icon(Icons.sort_rounded),
            onSelected: _sortBy,
            itemBuilder: (_) => _sortItems(t),
          ),
          ActionMenuButton<VoidCallback>(
            key: const ValueKey('hostsMenu'),
            tooltip: t.moreActions,
            onSelected: (run) => run(),
            itemBuilder: (_) => [
              PopupMenuItem(
                key: const ValueKey('newGroup'),
                enabled: _onNewGroup != null,
                value: _onNewGroup,
                child: MenuLabel(Icons.create_new_folder_outlined, t.newGroup),
              ),
              PopupMenuItem(
                key: const ValueKey('filterTags'),
                value: _showTags,
                child: MenuLabel(Icons.sell_outlined, t.tagsLabel),
              ),
              if (_showsPersonal)
                PopupMenuItem(
                  key: const ValueKey('importHosts'),
                  value: _import,
                  child: MenuLabel(Icons.import_export_rounded, t.importExportTitle),
                )
              else if (_linkCloud case final linkCloud?)
                PopupMenuItem(
                  key: const ValueKey('linkCloud'),
                  value: linkCloud,
                  child: MenuLabel(Icons.cloud_outlined, t.importCloud),
                ),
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
            onPressed: _onAdd,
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

  bool get _showsPersonal => _shown.all.contains(vault);

  void _import() => showImportHosts(context, vault);

  VoidCallback? get _linkCloud => switch (_shown.forNewEntries) {
    final SharedVault place => () => showCloudAccounts(context, place),
    _ => null,
  };

  Widget _hostLines(BuildContext context, {required EdgeInsetsGeometry padding, required List<Widget> above}) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final lists = [for (final place in _shown.all) (vault: place, list: _hostListOf(place))];
    final quick = _quickTarget();
    final markedId = switch (_marked) {
      final HostPlace place => _refOf(place),
      _ => null,
    };
    final noHosts = _shown.all.every((place) => place.hosts.isEmpty);
    final noneFound = lists.every((one) => one.list.isEmpty);
    final quickFirst = quick != null && (!quick.mayBeSearch || noneFound);
    final asCards = widget.desktop && !(vault.preferences.hostsAsList ?? false);
    final nothing = noHosts
        ? t.noHostsYet
        : noneFound
        ? t.noHostsMatch
        : null;
    return LayoutBuilder(
      builder: (context, box) {
        final gap = context.shape.cardGap;
        final width = box.maxWidth - padding.horizontal;
        final columns = asCards ? ((width + gap) / (280 + gap)).floor().clamp(1, 6) : 1;
        final lines = <Widget Function()>[
          if (vault.sharedVaults.isNotEmpty)
            () => VaultSwitcher(vault: vault, padding: const EdgeInsets.symmetric(vertical: 6)),
          for (final widget in above) () => widget,
          if (quickFirst) () => _quickTile(context, quick),
          if (nothing != null && (quick == null || noHosts))
            () => Padding(
              padding: const EdgeInsets.only(top: 24, bottom: 12),
              child: Text(nothing, style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: c.muted, height: 1.5)),
            ),
          if (noHosts && _showsPersonal)
            () => Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton.icon(
                key: const ValueKey('importFirstHosts'),
                icon: const Icon(Icons.download_rounded, size: 18),
                label: Text(t.firstStepsImport),
                onPressed: _import,
              ),
            )
          else if (_linkCloud case final linkCloud? when noHosts)
            () => Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton.icon(
                key: const ValueKey('linkFirstCloud'),
                icon: const Icon(Icons.cloud_outlined, size: 18),
                label: Text(t.importCloud),
                onPressed: linkCloud,
              ),
            ),
          for (final (vault: place, :list) in lists) ...[
            if (lists.length > 1 && (place.hosts.isNotEmpty || !_filtered) && !(_filtered && list.isEmpty))
              () => VaultHeading(place),
            for (final group in [..._shownGroups(place, list), if (_dragging && !list.byGroup.containsKey('')) '']) ...[
              () => _dropsInto(place, group, _groupHeader(context, place, group, list)),
              if (!_filtered && _hostsShown(place, group))
                for (final link in cloudLinksOfGroup(place, group)) () => CloudGroupLine(vault: place, link: link),
              if (_hostsShown(place, group))
                for (var i = 0; i < list.hostsIn(group).length; i += columns)
                  () => _dropsInto(
                    place,
                    group,
                    asCards
                        ? _cards(place, list.hostsIn(group), i, columns, gap, markedId)
                        : _rowInList(place, list.hostsIn(group), i, markedId),
                  ),
            ],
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

  Widget _cards(Vault place, List<HostEntry> hosts, int first, int columns, double gap, String? markedId) => Padding(
    padding: EdgeInsets.only(bottom: gap),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = first; i < first + columns; i++) ...[
          if (i > first) SizedBox(width: gap),
          Expanded(
            child: i < hosts.length ? _hostCard(place.at(hosts[i]), HostCardShape.card, markedId) : const SizedBox(),
          ),
        ],
      ],
    ),
  );

  Widget _rowInList(Vault place, List<HostEntry> hosts, int i, String? markedId) {
    final c = context.colors;
    if (context.shape.phone) {
      return GroupedRow(
        first: i == 0,
        last: i == hosts.length - 1,
        indent: 64,
        child: _hostCard(place.at(hosts[i]), HostCardShape.row, markedId),
      );
    }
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
      child: _hostCard(place.at(hosts[i]), HostCardShape.row, markedId),
    );
  }

  static BorderRadius? _roundedEnds({required bool first, required bool last, required Radius round}) => !first && !last
      ? null
      : BorderRadius.vertical(top: first ? round : Radius.zero, bottom: last ? round : Radius.zero);

  List<HostEntry> _draggedWith(HostPlace place) => !selected.contains(_refOf(place))
      ? [place.host]
      : switch (_changeableSelection) {
          (:final vault, :final hosts) when vault == place.vault => hosts,
          _ => [place.host],
        };

  Widget _hostCard(HostPlace place, HostCardShape shape, String? markedId) => ScrollIntoView(
    when: markedId == _refOf(place),
    child: HostCard(
      vault: place.vault,
      host: place.host,
      shape: shape,
      selected: selected.contains(_refOf(place)),
      open: idInPanel == _refOf(place) || markedId == _refOf(place),
      connected: widget.connected,
      activeTags: _filterTags,
      files: widget.onFiles != null,
      logs: widget.onLogs != null,
      onTap: () => _tap(place),
      onLongPress: () => toggleSelected(_refOf(place)),
      onAction: (action) => _onAction(action, place),
      onTag: widget.desktop ? _toggleTag : null,
      dragged: widget.desktop && place.vault.takesChanges ? () => _draggedWith(place) : null,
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

  bool _accepts(Object dragged, Vault place, String group) => switch (dragged) {
    DraggedHosts(:final vault, :final hosts) => vault == place && hosts.any((h) => canonicalGroup(h.group) != group),
    DraggedGroup(:final vault, :final path) => vault == place && canMoveGroup(place, path, group),
    _ => false,
  };

  Future<void> _drop(Object dragged, Vault place, String group) async {
    switch (dragged) {
      case DraggedHosts(:final hosts):
        moveHosts(context, place, hosts, group);
        clearSelection();
      case DraggedGroup(:final path):
        await _changeGroup(() => dropGroup(context, place, path, group));
    }
  }

  Widget _dropsInto(Vault place, String group, Widget child) => !widget.desktop
      ? child
      : DragTarget<Object>(
          onWillAcceptWithDetails: (d) {
            final accepts = _accepts(d.data, place, group);
            final isFromHere = switch (d.data) {
              DraggedHosts(:final vault) => vault == place,
              _ => false,
            };
            final lit = accepts || isFromHere ? (place, group) : null;
            if (_dropGroup != lit) setState(() => _dropGroup = lit);
            return accepts;
          },
          onAcceptWithDetails: (d) => _drop(d.data, place, group),
          builder: (_, _, _) => child,
        );

  Widget _groupHeader(BuildContext context, Vault place, String group, HostList list) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final name = group.isEmpty ? t.ungrouped : leafOf(group);
    final count = list.countUnder(group);
    final settings = place.groupNamed(group)?.hasSettings ?? false;
    final collapsed = !_filtered && foldedGroups(place).contains(group);
    final toggle = _filtered ? null : () => _toggleFolder(place, group);
    final droppable = _dragging && _dropGroup == (place, group);
    final id = place.refTo(group);
    final header = Container(
      key: ValueKey('group-$id'),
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
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          canRequestFocus: false,
          excludeFromSemantics: true,
          borderRadius: BorderRadius.circular(10),
          onTap: toggle,
          child: Row(
            children: [
              IconButton(
                key: ValueKey('folderToggle-$id'),
                tooltip: collapsed ? t.expandFolder : t.collapseFolder,
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  collapsed ? Icons.chevron_right_rounded : Icons.expand_more_rounded,
                  size: 20,
                  color: c.muted,
                  textDirection: Directionality.of(context),
                ),
                onPressed: toggle,
              ),
              Flexible(
                fit: widget.desktop ? FlexFit.loose : FlexFit.tight,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        name,
                        overflow: TextOverflow.ellipsis,
                        style: (widget.desktop ? text.titleSmall : text.labelLarge)?.copyWith(
                          color: c.groupInk,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _HostCount(count),
                  ],
                ),
              ),
              if (group.isNotEmpty) ...[
                const SizedBox(width: 4),
                IconButton(
                  key: ValueKey('openFolder-$id'),
                  tooltip: t.openFolderHosts,
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.playlist_play_rounded, size: 20, color: c.muted),
                  onPressed: count == 0
                      ? null
                      : () => _connectAll([for (final host in list.hostsUnder(group)) place.at(host)]),
                ),
                if (place.takesChanges) ...[
                  IconButton(
                    key: ValueKey('groupSettings-$id'),
                    tooltip: t.groupSettings,
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.tune_rounded, size: 18, color: settings ? c.brand : c.muted),
                    onPressed: () => _editGroup(place, group),
                  ),
                  _groupMenu(t, place, group),
                ],
              ],
            ],
          ),
        ),
      ),
    );
    if (!widget.desktop || group.isEmpty) return header;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onSecondaryTapUp: (tap) => _groupMenuAt(tap.globalPosition, place, group, list.hostsUnder(group)),
      child: !place.takesChanges
          ? header
          : MouseDrag(
              data: DraggedGroup(place, group),
              icon: Icons.folder_outlined,
              label: name,
              onMove: _dragTo,
              onEnd: _endDrag,
              child: header,
            ),
    );
  }

  Future<void> _groupMenuAt(Offset at, Vault place, String group, List<HostEntry> hosts) async {
    final t = AppLocalizations.of(context);
    final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
    final run = await showMenu<VoidCallback>(
      context: context,
      position: RelativeRect.fromRect(at & const Size(1, 1), Offset.zero & overlay.size),
      items: [
        PopupMenuItem(
          key: const ValueKey('groupOpenAll'),
          enabled: hosts.isNotEmpty,
          value: () => _connectAll([for (final host in hosts) place.at(host)]),
          child: MenuLabel(Icons.playlist_play_rounded, t.openFolderHosts),
        ),
        if (place.takesChanges) ...[
          PopupMenuItem(
            key: const ValueKey('groupEdit'),
            value: () => _editGroup(place, group),
            child: MenuLabel(Icons.tune_rounded, t.groupSettings),
          ),
          ..._groupActions(t, place, group),
        ],
      ],
    );
    run?.call();
  }

  Widget _groupMenu(AppLocalizations t, Vault place, String group) => ActionMenuButton<VoidCallback>(
    key: ValueKey('groupMenu-${place.refTo(group)}'),
    tooltip: t.moreActions,
    iconSize: 18,
    iconColor: context.colors.muted,
    onSelected: (run) => run(),
    itemBuilder: (_) => _groupActions(t, place, group),
  );

  List<PopupMenuEntry<VoidCallback>> _groupActions(AppLocalizations t, Vault place, String group) => [
    PopupMenuItem(
      key: const ValueKey('groupAddHost'),
      value: () => _addHost(vault: place, group: group),
      child: MenuLabel(Icons.add_rounded, t.addHostHere),
    ),
    PopupMenuItem(
      key: const ValueKey('groupAddGroup'),
      value: () => createGroupWithDialog(context, place, parent: group),
      child: MenuLabel(Icons.create_new_folder_outlined, t.newSubgroup),
    ),
    const PopupMenuDivider(),
    PopupMenuItem(
      key: const ValueKey('groupRename'),
      value: () => _changeGroup(() => renameGroupWithDialog(context, place, group)),
      child: MenuLabel(Icons.drive_file_rename_outline_rounded, t.renameAction),
    ),
    PopupMenuItem(
      key: const ValueKey('groupMove'),
      value: () => _changeGroup(() => moveGroupWithDialog(context, place, group)),
      child: MenuLabel(Icons.drive_file_move_outlined, t.moveAction),
    ),
    if (mayCopyFrom(place))
      PopupMenuItem(
        key: const ValueKey('groupMoveToVault'),
        value: () => _moveGroupToVault(place, group),
        child: MenuLabel(moveToVaultIcon, t.moveToVault),
      ),
    PopupMenuItem(
      key: const ValueKey('groupDelete'),
      value: () => _changeGroup(() => deleteGroupWithDialog(context, place, group)),
      child: MenuLabel.delete(t.deleteAction),
    ),
  ];

  Future<void> _changeGroup(Future<Object?> Function() change) async {
    if (idInPanel?.startsWith(_groupId('')) ?? false) {
      if (!await leaveEditor()) return;
    }
    await change();
  }
}
