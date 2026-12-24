import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../platform/open_link.dart';
import '../ssh/port_forwarding.dart';
import '../ssh/ssh_connector.dart' show ConnectException;
import '../terminal/terminal_options.dart' show reconnectDelays;
import '../theme.dart';
import '../vault/models.dart';
import '../vault/take_back.dart';
import '../vault/vault.dart';
import 'host_editor_page.dart' show showNewHostEditor;
import 'item_card.dart';
import 'terminal_panel.dart' show connectProblemText;
import 'undo.dart';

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
    return t.forwardListening('$address:${active.boundPort}', active.connections);
  }
  final problem = manager.problemOf(rule.id);
  final reason = problem == null ? null : forwardProblemText(t, rule, problem, manager.causeOf(rule.id));
  final retryIn = manager.retryIn(rule.id);
  if (retryIn != null) {
    return '$reason ${t.reconnectingIn(retryIn, manager.attemptOf(rule.id), reconnectDelays.length)}';
  }
  return manager.isOn(rule.id) ? t.statusConnecting : reason ?? t.forwardStopped;
}

typedef ConnectRule = RuleConnect Function(BuildContext context, HostEntry host);

/// Port forwarding rules: start and stop them, add, edit, delete. A running
/// rule keeps its own connection to its host.
class PortForwardsPage extends StatelessWidget {
  const PortForwardsPage({super.key, required this.vault, required this.manager, required this.connect});

  final Vault vault;
  final ForwardManager manager;

  /// Opens an authenticated connection to a saved host (asking for its
  /// password or host key when needed).
  final ConnectRule connect;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([vault, manager]),
      builder: (context, _) {
        final noHost = !vault.hosts.any((h) => h.isSsh);
        final rules = vault.forwards;
        return Scaffold(
          appBar: AppBar(
            title: Text(t.forwardsTitle),
            actions: [
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 12),
                child: HeaderAddButton(
                  key: const ValueKey('addForward'),
                  label: t.addForward,
                  onPressed: noHost ? null : () => showForwardEditor(context, vault),
                ),
              ),
            ],
          ),
          body: rules.isEmpty
              ? EmptyPage(
                  text: noHost ? t.forwardsNeedHost : t.noForwardsYet,
                  action: noHost
                      ? FilledButton.icon(
                          key: const ValueKey('forwardsAddHost'),
                          icon: const Icon(Icons.add, size: 18),
                          label: Text(t.addHost),
                          onPressed: () => showNewHostEditor(context, vault),
                        )
                      : null,
                )
              : ListView.separated(
                  padding: listPadding(context),
                  itemCount: rules.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, i) =>
                      _RuleCard(rule: rules[i], vault: vault, manager: manager, connect: connect),
                ),
        );
      },
    );
  }
}

class _RuleCard extends StatelessWidget {
  const _RuleCard({required this.rule, required this.vault, required this.manager, required this.connect});

  final PortForwardEntry rule;
  final Vault vault;
  final ForwardManager manager;
  final ConnectRule connect;

  Future<void> _edit(BuildContext context, {bool copy = false}) async {
    final saved = await showForwardEditor(context, vault, rule: rule, copy: copy);
    if (saved == null || copy || !context.mounted) return;
    final host = vault.entry<HostEntry>(saved.hostId);
    final sameHost = saved.hostId == rule.hostId;
    await manager.restart(saved, connect: sameHost || host == null ? null : connect(context, host));
  }

  Future<void> _delete(BuildContext context) async {
    final deleted = deleteWithUndo(context, vault, rule, AppLocalizations.of(context).forwardDeleted(rule.name));
    await manager.stop(rule.id);
    await deleted;
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final host = vault.entry<HostEntry>(rule.hostId);
    final active = manager.active(rule.id);
    final on = manager.isOn(rule.id);
    final usable = host != null && host.isSsh;
    void toggle() => on ? manager.stop(rule.id) : manager.start(rule, connect(context, host!));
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
      child: Padding(
        padding: const EdgeInsetsDirectional.only(end: 4),
        child: Row(
          children: [
            Expanded(
              child: InkWell(
                onDoubleTap: on || usable ? toggle : null,
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 8, 12),
                  child: Row(
                    children: [
                      Icon(
                        Icons.swap_horiz_rounded,
                        color: active != null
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
                                if (rule.autoStart)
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
                onPressed: () => showLink(context, forwardedPage(rule, active.boundPort!)),
              ),
            Switch(
              key: ValueKey('forwardSwitch-${rule.name}'),
              value: on,
              onChanged: on || usable ? (_) => toggle() : null,
            ),
            PopupMenuButton<String>(
              key: ValueKey('forwardMenu-${rule.name}'),
              onSelected: (action) => switch (action) {
                'edit' => _edit(context),
                'duplicate' => _edit(context, copy: true),
                _ => _delete(context),
              },
              itemBuilder: (_) => [
                PopupMenuItem(value: 'edit', child: Text(t.editAction)),
                PopupMenuItem(
                  key: const ValueKey('duplicateForward'),
                  value: 'duplicate',
                  child: Text(t.duplicateAction),
                ),
                PopupMenuItem(value: 'delete', child: Text(t.deleteAction)),
              ],
            ),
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

Future<PortForwardEntry?> showForwardEditor(
  BuildContext context,
  Vault vault, {
  PortForwardEntry? rule,
  bool copy = false,
}) => showDialog<PortForwardEntry>(
  context: context,
  builder: (_) => _ForwardEditor(vault: vault, rule: rule, copy: copy),
);

class _ForwardEditor extends StatefulWidget {
  const _ForwardEditor({required this.vault, this.rule, required this.copy});

  final Vault vault;
  final PortForwardEntry? rule;
  final bool copy;

  @override
  State<_ForwardEditor> createState() => _ForwardEditorState();
}

class _ForwardEditorState extends State<_ForwardEditor> {
  final _form = GlobalKey<FormState>();
  late final _hosts = widget.vault.hosts.where((h) => h.isSsh).toList();
  late final _name = TextEditingController();
  late final _bindHost = TextEditingController(text: widget.rule?.bindHost ?? '127.0.0.1');
  late final _bindPort = TextEditingController(text: widget.rule == null ? '' : '${widget.rule!.bindPort}');
  late final _destHost = TextEditingController(text: widget.rule?.destHost ?? 'localhost');
  late final _destPort = TextEditingController(
    text: widget.rule == null || widget.rule!.destPort == 0 ? '' : '${widget.rule!.destPort}',
  );
  late ForwardKind _kind = widget.rule?.kind ?? ForwardKind.local;
  late String? _hostId = widget.rule == null
      ? _hosts.firstOrNull?.id
      : _hosts.where((h) => h.id == widget.rule!.hostId).firstOrNull?.id;
  late var _autoStart = widget.rule?.autoStart ?? false;
  var _named = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_named) return;
    _named = true;
    final name = widget.rule?.name ?? '';
    _name.text = widget.copy ? AppLocalizations.of(context).copyName(name) : name;
  }

  @override
  void dispose() {
    for (final c in [_name, _bindHost, _bindPort, _destHost, _destPort]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    final edited = PortForwardEntry(
      id: widget.copy ? widget.vault.newId() : widget.rule?.id ?? widget.vault.newId(),
      name: _name.text.trim(),
      hostId: _hostId!,
      kind: _kind,
      bindHost: _bindHost.text.trim(),
      bindPort: int.parse(_bindPort.text.trim()),
      destHost: _kind == ForwardKind.dynamic ? '' : _destHost.text.trim(),
      destPort: _kind == ForwardKind.dynamic ? 0 : int.parse(_destPort.text.trim()),
      autoStart: _autoStart,
    );
    final rule = onLatest(widget.vault, edited, opened: widget.rule);
    await widget.vault.put(rule);
    if (mounted) Navigator.pop(context, rule);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    String? required(String? v) => (v ?? '').trim().isEmpty ? t.fieldRequired : null;
    String? port(String? v) {
      final n = int.tryParse((v ?? '').trim());
      return n == null || n < 1 || n > 65535 ? t.portInvalid : null;
    }

    Widget ltr(
      TextEditingController controller,
      String label,
      Key key, {
      bool number = false,
      String? Function(String?)? validator,
    }) => TextFormField(
      key: key,
      controller: controller,
      textDirection: TextDirection.ltr,
      keyboardType: number ? TextInputType.number : TextInputType.url,
      autocorrect: false,
      validator: validator,
      decoration: InputDecoration(labelText: label),
    );

    return AlertDialog(
      title: Text(widget.rule == null || widget.copy ? t.addForward : t.editForward),
      content: SizedBox(
        width: 520,
        child: Form(
          key: _form,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextFormField(
                  key: const ValueKey('forwardName'),
                  controller: _name,
                  autofocus: true,
                  validator: required,
                  decoration: InputDecoration(labelText: t.forwardNameLabel, hintText: t.forwardNameHint),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  key: const ValueKey('forwardHost'),
                  initialValue: _hostId,
                  isExpanded: true,
                  decoration: InputDecoration(labelText: t.forwardHostLabel),
                  validator: (v) => v == null ? t.fieldRequired : null,
                  items: [for (final h in _hosts) DropdownMenuItem(value: h.id, child: Text(h.name))],
                  onChanged: (v) => setState(() => _hostId = v),
                ),
                const SizedBox(height: 12),
                SegmentedButton<ForwardKind>(
                  key: const ValueKey('forwardKind'),
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(value: ForwardKind.local, label: Text(t.forwardLocal)),
                    ButtonSegment(value: ForwardKind.remote, label: Text(t.forwardRemote)),
                    ButtonSegment(value: ForwardKind.dynamic, label: Text(t.forwardDynamic)),
                  ],
                  selected: {_kind},
                  onSelectionChanged: (s) => setState(() => _kind = s.first),
                ),
                const SizedBox(height: 6),
                Text(switch (_kind) {
                  ForwardKind.local => t.forwardLocalHelp,
                  ForwardKind.remote => t.forwardRemoteHelp,
                  ForwardKind.dynamic => t.forwardDynamicHelp,
                }, style: TextStyle(color: context.colors.muted, fontSize: 13, height: 1.4)),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: ltr(
                        _bindHost,
                        _kind == ForwardKind.remote ? t.forwardServerAddress : t.forwardListenAddress,
                        const ValueKey('forwardBindHost'),
                        validator: required,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 2,
                      child: ltr(
                        _bindPort,
                        t.portLabel,
                        const ValueKey('forwardBindPort'),
                        number: true,
                        validator: port,
                      ),
                    ),
                  ],
                ),
                if (_kind != ForwardKind.dynamic) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: ltr(
                          _destHost,
                          t.forwardDestination,
                          const ValueKey('forwardDestHost'),
                          validator: required,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        flex: 2,
                        child: ltr(
                          _destPort,
                          t.portLabel,
                          const ValueKey('forwardDestPort'),
                          number: true,
                          validator: port,
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 6),
                SwitchListTile(
                  key: const ValueKey('forwardAutoStart'),
                  contentPadding: EdgeInsets.zero,
                  title: Text(t.forwardAutoStart),
                  subtitle: Text(t.forwardAutoStartHelp, style: TextStyle(color: context.colors.muted, fontSize: 12.5)),
                  value: _autoStart,
                  onChanged: (v) => setState(() => _autoStart = v),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(key: const ValueKey('saveForward'), onPressed: _save, child: Text(t.save)),
      ],
    );
  }
}
