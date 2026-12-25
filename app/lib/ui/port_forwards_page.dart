import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../platform/open_link.dart';
import '../settings/device_settings.dart';
import '../settings/forwards_at_start.dart';
import '../ssh/port_forwarding.dart';
import '../ssh/ssh_connector.dart' show ConnectException;
import '../theme.dart';
import '../vault/models.dart';
import '../vault/take_back.dart';
import '../vault/vault.dart';
import '../vault/when_unlocked.dart';
import 'editor_panel.dart';
import 'forward_editor.dart';
import 'host_editor_page.dart' show showNewHostEditor;
import 'item_card.dart';
import 'item_selection.dart';
import 'terminal_panel.dart' show connectProblemText;
import 'undo.dart';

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

String forwardStatusText(AppLocalizations t, PortForwardEntry rule, ForwardManager manager) {
  final active = manager.active(rule.id);
  if (active != null) {
    final address = rule.kind == ForwardKind.remote ? t.forwardOnServer : rule.bindHost;
    return t.forwardListening('$address:${active.boundPort}');
  }
  final problem = manager.problemOf(rule.id);
  final reason = problem == null ? null : forwardProblemText(t, rule, problem, manager.causeOf(rule.id));
  final retryIn = manager.retryIn(rule.id);
  if (retryIn != null) {
    return '$reason ${t.reconnectingIn(retryIn, manager.attemptOf(rule.id))}';
  }
  return manager.isOn(rule.id) ? t.statusConnecting : reason ?? t.forwardStopped;
}

typedef ConnectRule = RuleConnect Function(BuildContext context, HostEntry host);

class PortForwardsPage extends StatefulWidget {
  const PortForwardsPage({
    super.key,
    required this.vault,
    required this.settings,
    required this.manager,
    required this.connect,
  });

  final Vault vault;
  final DeviceSettingsStore settings;
  final ForwardManager manager;
  final ConnectRule connect;

  @override
  State<PortForwardsPage> createState() => _PortForwardsPageState();
}

class _PortForwardsPageState extends State<PortForwardsPage> with ItemSelection, EditorPanel {
  final _doubleClick = DoubleClick();

  Vault get _vault => widget.vault;
  ForwardManager get _manager => widget.manager;

  @override
  List<String> get shownIds => [for (final rule in _vault.forwards) rule.id];

  List<PortForwardEntry> get _selectedRules => [
    for (final rule in _vault.forwards)
      if (selected.contains(rule.id)) rule,
  ];

  @override
  void initState() {
    super.initState();
    reopenUnfinished<PortForwardEntry>(
      _vault,
      (id) =>
          ({onDone, guard}) =>
              ForwardEditorPage(vault: _vault, settings: widget.settings, id: id, onDone: onDone, guard: guard),
      open: _openAndApply,
    );
  }

  HostEntry? _hostOf(PortForwardEntry rule) => switch (_vault.entry<HostEntry>(rule.hostId)) {
    final host? when host.isSsh => host,
    _ => null,
  };

  void _add() {
    final (id, editor) = forwardEditor(_vault, widget.settings);
    openEditor(id, editor);
  }

  void _duplicate(PortForwardEntry rule) {
    final (id, editor) = forwardEditor(
      _vault,
      widget.settings,
      rule: rule,
      copyName: AppLocalizations.of(context).copyName(rule.name),
    );
    openEditor(id, editor);
  }

  void _edit(PortForwardEntry rule) {
    final (id, editor) = forwardEditor(_vault, widget.settings, rule: rule);
    _openAndApply(id, editor);
  }

  Future<void> _openAndApply(String id, EditorBuilder editor) async {
    final app = Navigator.of(context).context;
    await openEditor(id, editor);
    await _vault.whenUnlocked();
    final running = _manager.runningRule(id);
    final saved = _vault.entry<PortForwardEntry>(id);
    if (running == null || saved == null || _worksTheSame(saved, running)) return;
    final host = _hostOf(saved);
    if (host == null) return _manager.stop(id);
    if (!app.mounted) return;
    await _manager.restart(saved, connect: saved.hostId == running.hostId ? null : widget.connect(app, host));
  }

  static bool _worksTheSame(PortForwardEntry a, PortForwardEntry b) =>
      a.hostId == b.hostId &&
      a.kind == b.kind &&
      a.bindHost == b.bindHost &&
      a.bindPort == b.bindPort &&
      a.destHost == b.destHost &&
      a.destPort == b.destPort;

  void _toggle(PortForwardEntry rule) {
    if (_manager.isOn(rule.id)) {
      _manager.stop(rule.id);
    } else if (_hostOf(rule) case final host?) {
      _manager.start(rule, widget.connect(context, host));
    }
  }

  Future<void> _start(List<PortForwardEntry> rules) async {
    clearSelection();
    await _manager.startAll([
      for (final rule in rules)
        if (_hostOf(rule) case final host?) (rule, widget.connect(context, host)),
    ]);
  }

  Future<void> _stop(List<PortForwardEntry> rules) async {
    clearSelection();
    await Future.wait([for (final rule in rules) _manager.stop(rule.id)]);
  }

  Future<void> _delete(List<PortForwardEntry> rules) async {
    if (rules.isEmpty) return;
    final t = AppLocalizations.of(context);
    final show = undoOf(context);
    final takeBack = await changeForNow(_vault, deleting: rules);
    if (mounted) clearSelection();
    show(rules.length == 1 ? t.forwardDeleted(rules.single.name) : t.forwardsDeleted(rules.length), takeBack);
    await Future.wait([for (final rule in rules) _manager.stop(rule.id)]);
  }

  @override
  void deleteSelected() => _delete(_selectedRules);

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
              onPressed: noHost ? null : _add,
            ),
          ),
        ],
      );
    }
    final rules = _selectedRules;
    return selectionAppBar([
      if (rules.any((rule) => !_manager.isOn(rule.id) && _hostOf(rule) != null))
        SelectionAction('startSelected', Icons.play_arrow_rounded, t.startForward, () => _start(rules)),
      if (rules.any((rule) => _manager.isOn(rule.id)))
        SelectionAction('stopSelected', Icons.stop_rounded, t.stopForward, () => _stop(rules)),
      SelectionAction('deleteSelected', Icons.delete_outline_rounded, t.deleteAction, deleteSelected, danger: true),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([_vault, _manager, widget.settings]),
      builder: (context, _) {
        forgetMissing((id) => _vault.entry<PortForwardEntry>(id) != null);
        final noHost = !_vault.hosts.any((h) => h.isSsh);
        final rules = _vault.forwards;
        return endsSelectionFirst(
          besideEditor(
            closed: !_vault.isUnlocked,
            Scaffold(
              appBar: _bar(t, noHost: noHost),
              body: rules.isEmpty
                  ? EmptyPage(
                      text: noHost ? t.forwardsNeedHost : t.noForwardsYet,
                      action: noHost
                          ? FilledButton.icon(
                              key: const ValueKey('forwardsAddHost'),
                              icon: const Icon(Icons.add, size: 18),
                              label: Text(t.addHost),
                              onPressed: () => showNewHostEditor(context, _vault),
                            )
                          : null,
                    )
                  : ListView.separated(
                      padding: listPadding(context),
                      itemCount: rules.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (context, i) => _card(t, rules[i]),
                    ),
            ),
          ),
        );
      },
    );
  }

  Widget _card(AppLocalizations t, PortForwardEntry rule) => _RuleCard(
    rule: rule,
    vault: _vault,
    manager: _manager,
    startsHere: widget.settings.value.startsHere(rule),
    selected: selected.contains(rule.id),
    open: idInPanel == rule.id,
    onToggle: () => _toggle(rule),
    onTap: () {
      if (!tapSelects(rule.id) && _doubleClick.completes(rule.id)) _toggle(rule);
    },
    onLongPress: () => toggleSelected(rule.id),
    menu: PopupMenuButton<VoidCallback>(
      key: ValueKey('forwardMenu-${rule.name}'),
      tooltip: t.moreActions,
      onSelected: (run) => run(),
      itemBuilder: (_) => [
        PopupMenuItem(key: const ValueKey('editForward'), value: () => _edit(rule), child: Text(t.editAction)),
        PopupMenuItem(
          key: const ValueKey('selectItem'),
          value: () => toggleSelected(rule.id),
          child: Text(t.selectAction),
        ),
        PopupMenuItem(
          key: const ValueKey('duplicateForward'),
          value: () => _duplicate(rule),
          child: Text(t.duplicateAction),
        ),
        PopupMenuItem(value: () => _delete([rule]), child: Text(t.deleteAction)),
      ],
    ),
  );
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
    final host = vault.entry<HostEntry>(rule.hostId);
    final active = manager.active(rule.id);
    final on = manager.isOn(rule.id);
    final usable = host != null && host.isSsh;
    final offBecauseOfHost = !on && manager.problemOf(rule.id) == null && host != null && !host.isSsh;
    final status = offBecauseOfHost ? t.forwardNeedsSsh : forwardStatusText(t, rule, manager);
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
      shape: selected || open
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
                              style: TextStyle(
                                fontSize: 12,
                                color: manager.problemOf(rule.id) != null ? c.danger : c.muted,
                              ),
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
