import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../platform/open_link.dart';
import '../settings/device_settings.dart';
import '../settings/forwards_at_start.dart';
import '../ssh/port_forwarding.dart';
import '../ssh/ssh_connector.dart' show ConnectException;
import '../theme.dart';
import '../vault/models.dart';
import '../vault/shown_vaults.dart';
import '../vault/take_back.dart';
import '../vault/vault.dart';
import '../vault/when_unlocked.dart';
import 'action_menu.dart';
import 'copy_to_vault.dart';
import 'editor_panel.dart';
import 'forward_editor.dart';
import 'grouped_list.dart';
import 'host_editor_page.dart' show showNewHostEditor;
import 'item_card.dart';
import 'item_selection.dart';
import 'terminal_panel.dart' show connectProblemText;
import 'undo.dart';
import 'vault_switcher.dart';

export 'forward_editor.dart' show showForwardEditor;

String forwardProblemText(AppLocalizations t, PortForwardEntry rule, ForwardProblem problem, ConnectException? cause) =>
    switch (problem) {
      ForwardProblem.connectFailed when cause == null => t.forwardErrorConnect,
      ForwardProblem.connectFailed => switch (cause!.via) {
        null => connectProblemText(t, cause.problem),
        final via => t.errConnVia(via, connectProblemText(t, cause.problem)),
      },
      ForwardProblem.portInUse => t.forwardErrorPort(rule.bindPort),
      ForwardProblem.portNotAllowed => t.forwardErrorLowPort(rule.bindPort),
      ForwardProblem.addressNotHere => t.forwardErrorAddress(rule.bindHost),
      ForwardProblem.refusedByServer => t.forwardErrorRefused(rule.bindPort),
      ForwardProblem.failed => t.forwardErrorFailed,
    };

String forwardStatusText(AppLocalizations t, String id, PortForwardEntry rule, ForwardManager manager) {
  final active = manager.active(id);
  if (active != null) {
    final address = rule.kind == ForwardKind.remote ? t.forwardOnServer : rule.bindHost;
    return t.forwardListening('$address:${active.boundPort}');
  }
  final problem = manager.problemOf(id);
  final reason = problem == null ? null : forwardProblemText(t, rule, problem, manager.causeOf(id));
  final retryIn = manager.retryIn(id);
  if (retryIn != null) {
    return '$reason ${t.reconnectingIn(retryIn, manager.attemptOf(id))}';
  }
  return manager.isOn(id) ? t.statusConnecting : reason ?? t.forwardStopped;
}

typedef RulePlace = ({Vault vault, PortForwardEntry rule});

typedef ConnectRule = RuleConnect Function(BuildContext context, HostPlace place);

class PortForwardsPage extends StatefulWidget {
  const PortForwardsPage({
    super.key,
    required this.vault,
    required this.settings,
    required this.manager,
    required this.connect,
  });

  final PersonalVault vault;
  final DeviceSettingsStore settings;
  final ForwardManager manager;
  final ConnectRule connect;

  @override
  State<PortForwardsPage> createState() => _PortForwardsPageState();
}

class _PortForwardsPageState extends State<PortForwardsPage> with ItemSelection, EditorPanel {
  final _doubleClick = DoubleClick();

  PersonalVault get _vault => widget.vault;
  ForwardManager get _manager => widget.manager;
  ShownVaults get _shown => ShownVaults.of(_vault);

  List<RulePlace> get _rules => [
    for (final vault in _shown.all)
      for (final rule in vault.forwards) (vault: vault, rule: rule),
  ];

  static String _idOf(RulePlace place) => place.vault.refTo(place.rule.id);

  @override
  List<String> get shownIds => [for (final place in _rules) _idOf(place)];

  List<RulePlace> get _selectedRules => [
    for (final place in _rules)
      if (selected.contains(_idOf(place))) place,
  ];

  @override
  void initState() {
    super.initState();
    reopenUnfinished<PortForwardEntry>(
      _vault,
      (vault, id) => _openAndApply(
        vault,
        id,
        ({onDone, guard}) =>
            ForwardEditorPage(vault: vault, settings: widget.settings, id: id, onDone: onDone, guard: guard),
      ),
    );
  }

  HostPlace? _hostOf(RulePlace place) => switch (place.vault.entry<HostEntry>(place.rule.hostId)) {
    final host? when host.isSsh => place.vault.at(host),
    _ => null,
  };

  void _add(Vault vault) {
    final (id, editor) = forwardEditor(vault, widget.settings, onVault: _add);
    openEditor(vault.refTo(id), editor, vault: vault);
  }

  void _duplicate(RulePlace place) {
    final (:vault, :rule) = place;
    final (id, editor) = forwardEditor(
      vault,
      widget.settings,
      rule: rule,
      copyName: AppLocalizations.of(context).copyName(rule.name),
    );
    openEditor(vault.refTo(id), editor, vault: vault);
  }

  void _edit(RulePlace place) {
    final (id, editor) = forwardEditor(place.vault, widget.settings, rule: place.rule);
    _openAndApply(place.vault, id, editor);
  }

  Future<void> _openAndApply(Vault vault, String ruleId, EditorBuilder editor) async {
    final app = Navigator.of(context).context;
    final id = vault.refTo(ruleId);
    await openEditor(id, editor, vault: vault);
    await _vault.whenUnlocked();
    final running = _manager.runningRule(id);
    final saved = vault.entry<PortForwardEntry>(ruleId);
    if (running == null || saved == null || _worksTheSame(saved, running)) return;
    final host = _hostOf((vault: vault, rule: saved));
    if (host == null) return _manager.stop(id);
    if (!app.mounted) return;
    await _manager.restart(id, saved, connect: saved.hostId == running.hostId ? null : widget.connect(app, host));
  }

  static bool _worksTheSame(PortForwardEntry a, PortForwardEntry b) =>
      a.hostId == b.hostId &&
      a.kind == b.kind &&
      a.bindHost == b.bindHost &&
      a.bindPort == b.bindPort &&
      a.destHost == b.destHost &&
      a.destPort == b.destPort;

  RuleToRun? _toRun(RulePlace place) => switch (_hostOf(place)) {
    final host? => (id: _idOf(place), rule: place.rule, connect: widget.connect(context, host)),
    null => null,
  };

  void _toggle(RulePlace place) {
    if (_manager.isOn(_idOf(place))) {
      _manager.stop(_idOf(place));
    } else if (_toRun(place) case final rule?) {
      _manager.start(rule);
    }
  }

  Future<void> _start(List<RulePlace> places) async {
    clearSelection();
    await _manager.startAll([for (final place in places) ?_toRun(place)]);
  }

  Future<void> _stop(List<RulePlace> places) async {
    clearSelection();
    await Future.wait([for (final place in places) _manager.stop(_idOf(place))]);
  }

  Future<void> _delete(List<RulePlace> places) async {
    if (places.isEmpty || places.any((place) => !place.vault.takesChanges)) return;
    final t = AppLocalizations.of(context);
    final show = undoOf(context);
    final takeBack = await deleteFromVaults([for (final (:vault, :rule) in places) (vault: vault, entry: rule)]);
    if (mounted) clearSelection();
    show(places.length == 1 ? t.forwardDeleted(places.single.rule.name) : t.forwardsDeleted(places.length), takeBack);
    await Future.wait([for (final place in places) _manager.stop(_idOf(place))]);
  }

  @override
  void deleteSelected() => _delete(_selectedRules);

  VoidCallback? _onAdd({required bool noHost}) => switch (_shown.forNewEntries) {
    final vault? when !noHost => () => _add(vault),
    _ => null,
  };

  PreferredSizeWidget _bar(AppLocalizations t, {required bool noHost}) {
    if (!selecting) {
      return AppBar(
        title: Text(t.forwardsTitle),
        actions: [
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 12),
            child: HeaderAddButton(
              key: const ValueKey('addForward'),
              label: t.addForward,
              onPressed: _onAdd(noHost: noHost),
            ),
          ),
        ],
      );
    }
    final rules = _selectedRules;
    final changeable = rules.every((place) => place.vault.takesChanges);
    final vaults = {for (final place in rules) place.vault};
    return selectionAppBar([
      if (rules.any((place) => !_manager.isOn(_idOf(place)) && _hostOf(place) != null))
        SelectionAction('startSelected', Icons.play_arrow_rounded, t.startForward, () => _start(rules)),
      if (rules.any((place) => _manager.isOn(_idOf(place))))
        SelectionAction('stopSelected', Icons.stop_rounded, t.stopForward, () => _stop(rules)),
      if (vaults.length == 1 && mayCopyFrom(vaults.single))
        SelectionAction(
          'copyToVaultSelected',
          Icons.content_copy_rounded,
          t.copyToVault,
          () => copyToVaultWithDialog(context, vaults.single, [for (final place in rules) place.rule]),
        ),
      if (changeable)
        SelectionAction('deleteSelected', Icons.delete_outline_rounded, t.deleteAction, deleteSelected, danger: true),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([_vault, _shown, _manager, widget.settings]),
      builder: (context, _) {
        final rules = _rules, ids = {...shownIds};
        forgetMissing(ids.contains);
        final noHost = !_shown.all.any((vault) => vault.hosts.any((host) => host.isSsh));
        return endsSelectionFirst(
          besideEditor(
            closed: !_vault.isUnlocked,
            Scaffold(
              appBar: _bar(t, noHost: noHost),
              body: withVaultSwitcher(
                _vault,
                rules.isEmpty
                    ? EmptyPage(
                        text: noHost ? t.forwardsNeedHost : t.noForwardsYet,
                        action: noHost
                            ? FilledButton.icon(
                                key: const ValueKey('forwardsAddHost'),
                                icon: const Icon(Icons.add, size: 18),
                                label: Text(t.addHost),
                                onPressed: () => showNewHostEditor(context, _shown.forNewEntries ?? _vault),
                              )
                            : null,
                      )
                    : ListView.separated(
                        padding: listPadding(context),
                        itemCount: rules.length,
                        separatorBuilder: (context, _) => SizedBox(height: context.shape.phone ? 0 : 8),
                        itemBuilder: (context, i) => context.shape.phone
                            ? GroupedRow(
                                first: i == 0,
                                last: i == rules.length - 1,
                                indent: 54,
                                child: _card(t, rules[i]),
                              )
                            : _card(t, rules[i]),
                      ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _card(AppLocalizations t, RulePlace place) {
    final (:vault, :rule) = place;
    final id = _idOf(place);
    return _RuleCard(
      rule: rule,
      vault: vault,
      manager: _manager,
      startsHere: vault is PersonalVault && widget.settings.value.startsHere(rule),
      selected: selected.contains(id),
      open: idInPanel == id,
      onToggle: () => _toggle(place),
      onTap: () {
        if (!tapSelects(id) && _doubleClick.completes(id)) _toggle(place);
      },
      onLongPress: () => toggleSelected(id),
      menu: ActionMenuButton<VoidCallback>(
        key: ValueKey('forwardMenu-${rule.name}'),
        tooltip: t.moreActions,
        onSelected: (run) => run(),
        itemBuilder: (_) => [
          if (vault.takesChanges)
            PopupMenuItem(
              key: const ValueKey('editForward'),
              value: () => _edit(place),
              child: MenuLabel(Icons.edit_outlined, t.editAction),
            ),
          PopupMenuItem(
            key: const ValueKey('selectItem'),
            value: () => toggleSelected(id),
            child: MenuLabel(Icons.check_circle_outline_rounded, t.selectAction),
          ),
          if (vault.takesChanges) ...[
            PopupMenuItem(
              key: const ValueKey('duplicateForward'),
              value: () => _duplicate(place),
              child: MenuLabel(Icons.copy_rounded, t.duplicateAction),
            ),
            if (mayCopyFrom(vault))
              PopupMenuItem(
                key: const ValueKey('forwardCopyToVault'),
                value: () => copyToVaultWithDialog(context, vault, [rule]),
                child: MenuLabel(Icons.content_copy_rounded, t.copyToVault),
              ),
            PopupMenuItem(value: () => _delete([place]), child: MenuLabel.delete(t.deleteAction)),
          ],
        ],
      ),
    );
  }
}

class _RuleCard extends StatelessWidget {
  const _RuleCard({
    required this.rule,
    required this.vault,
    required this.manager,
    required this.startsHere,
    required this.selected,
    required this.open,
    required this.onToggle,
    required this.onTap,
    required this.onLongPress,
    required this.menu,
  });

  final PortForwardEntry rule;
  final Vault vault;
  final ForwardManager manager;
  final bool startsHere;
  final bool selected;
  final bool open;
  final VoidCallback onToggle;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final Widget menu;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final id = vault.refTo(rule.id);
    final host = vault.entry<HostEntry>(rule.hostId);
    final active = manager.active(id);
    final on = manager.isOn(id);
    final usable = host != null && host.isSsh;
    final offBecauseOfHost = !on && manager.problemOf(id) == null && host != null && !host.isSsh;
    final status = offBecauseOfHost ? t.forwardNeedsSsh : forwardStatusText(t, id, rule, manager);
    final kindLabel = switch (rule.kind) {
      ForwardKind.local => t.forwardLocal,
      ForwardKind.remote => t.forwardRemote,
      ForwardKind.dynamic => t.forwardDynamic,
    };
    return Card(
      key: ValueKey('forward-${rule.name}'),
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      color: selected ? Color.alphaBlend(c.brand.withValues(alpha: 0.12), c.raised) : null,
      shape: GroupedRow.holds(context)
          ? const RoundedRectangleBorder()
          : selected || open
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: c.brand, width: 1.5),
            )
          : null,
      child: Padding(
        padding: const EdgeInsetsDirectional.only(end: 4),
        child: Row(
          children: [
            Expanded(
              child: InkWell(
                onTap: onTap,
                onLongPress: onLongPress,
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 8, 12),
                  child: Row(
                    children: [
                      Icon(
                        selected ? Icons.check_circle_rounded : Icons.swap_horiz_rounded,
                        key: selected ? const ValueKey('selectedItem') : null,
                        color: selected
                            ? c.brand
                            : active != null
                            ? c.success
                            : on
                            ? c.brandBright
                            : c.muted,
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 8,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(rule.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
                                  decoration: BoxDecoration(
                                    color: c.brand.withValues(alpha: 0.1),
                                    borderRadius: BorderRadius.circular(20),
                                  ),
                                  child: Text(kindLabel, style: TextStyle(fontSize: 12, color: c.brand)),
                                ),
                                ?VaultBadge.of(vault),
                                if (startsHere)
                                  Tooltip(
                                    message: t.forwardAutoStart,
                                    child: Icon(Icons.bolt_rounded, size: 16, color: c.muted),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              rule.summary,
                              textDirection: TextDirection.ltr,
                              textAlign: Directionality.of(context) == TextDirection.rtl
                                  ? TextAlign.right
                                  : TextAlign.left,
                              style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13, color: c.muted),
                            ),
                            Text(
                              '${host?.name ?? t.forwardHostMissing}  ·  $status',
                              key: ValueKey('forwardStatus-${rule.name}'),
                              style: TextStyle(fontSize: 12, color: manager.problemOf(id) != null ? c.danger : c.muted),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (active != null && rule.kind == ForwardKind.local)
              IconButton(
                key: ValueKey('forwardOpen-${rule.name}'),
                tooltip: t.forwardOpenInBrowser,
                icon: const Icon(Icons.open_in_browser_rounded),
                onPressed: () => showLink(context, forwardedPage(rule, active.boundPort)),
              ),
            Switch(
              key: ValueKey('forwardSwitch-${rule.name}'),
              value: on,
              onChanged: on || usable ? (_) => onToggle() : null,
            ),
            menu,
          ],
        ),
      ),
    );
  }
}

Uri forwardedPage(PortForwardEntry rule, int port) {
  const thisDevice = {'127.0.0.1', '0.0.0.0', '::1', '::', ''};
  return Uri(scheme: 'http', host: thisDevice.contains(rule.bindHost) ? 'localhost' : rule.bindHost, port: port);
}
