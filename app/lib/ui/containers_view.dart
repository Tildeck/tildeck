import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/containers.dart';
import '../theme.dart';
import 'action_menu.dart';
import 'file_texts.dart' show formatSize, ltr;
import 'panel_parts.dart';

typedef OpenContainer = void Function(ServerContainer container, ContainerView view);

class ContainersView extends StatefulWidget {
  const ContainersView({super.key, required this.monitor, required this.onOpen, required this.onDatabase});

  final ContainerMonitor monitor;
  final OpenContainer onOpen;
  final ValueChanged<ServerContainer> onDatabase;

  @override
  State<ContainersView> createState() => _ContainersViewState();
}

class _ContainersViewState extends State<ContainersView> {
  ContainerMonitor get _monitor => widget.monitor;

  @override
  void initState() {
    super.initState();
    _monitor.watch(this);
  }

  @override
  void dispose() {
    _monitor.unwatch(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _monitor,
    builder: (context, _) {
      final t = AppLocalizations.of(context);
      final containers = _monitor.containers;
      if (_monitor.refused) return SliverToBoxAdapter(child: PanelNote(t.dockerNotAllowed));
      if (_monitor.problem case final problem?) {
        return SliverToBoxAdapter(
          child: PanelNote(problem.isEmpty ? t.dockerUnavailable : '${t.dockerUnavailable}\n${ltr(problem)}'),
        );
      }
      if (containers == null) {
        return const SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator()),
          ),
        );
      }
      if (containers.isEmpty) return SliverToBoxAdapter(child: PanelNote(t.noContainers));
      final projects = <String, List<ServerContainer>>{};
      for (final container in [...containers]..sort((a, b) => a.name.compareTo(b.name))) {
        projects.putIfAbsent(container.project, () => []).add(container);
      }
      return SliverList.list(
        children: [
          for (final project in projects.keys.toList()..sort()) ...[
            if (project.isNotEmpty) _ProjectTitle(project),
            for (final container in projects[project]!)
              _ContainerRow(
                key: ValueKey('container-${container.name}'),
                container: container,
                load: _monitor.loads[container.id],
                busy: _monitor.isBusy(container.id),
                onOpen: (view) => widget.onOpen(container, view),
                onDatabase: () => widget.onDatabase(container),
                onAct: (action) => _act(container, action),
              ),
          ],
        ],
      );
    },
  );

  Future<void> _act(ServerContainer container, ContainerAction action) async {
    final t = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final monitor = _monitor;
    final name = ltr(container.name);
    final (question, verb) = switch (action) {
      ContainerAction.start => (null, ''),
      ContainerAction.stop => (t.stopContainerQuestion(name), t.containerStop),
      ContainerAction.restart => (t.restartContainerQuestion(name), t.containerRestart),
    };
    if (question != null) {
      final agreed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(question),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t.cancel)),
            FilledButton(
              key: const ValueKey('confirmContainerAction'),
              onPressed: () => Navigator.pop(context, true),
              child: Text(verb),
            ),
          ],
        ),
      );
      if (agreed != true) return;
    }
    final (outcome, reason) = await monitor.act(container, action);
    final problem = switch (outcome) {
      ActionOutcome.done => null,
      ActionOutcome.failed => t.containerActionFailed(name, ltr(reason)),
      ActionOutcome.noChannel => t.errNoFreeChannel,
      ActionOutcome.unknown => t.containerActionUnknown(name),
    };
    if (problem != null && messenger.mounted) messenger.showSnackBar(SnackBar(content: Text(problem)));
  }
}

class _ProjectTitle extends StatelessWidget {
  const _ProjectTitle(this.name);

  final String name;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsetsDirectional.fromSTEB(16, 14, 16, 2),
    child: Text(
      ltr(name),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: context.colors.muted, fontSize: 12, fontWeight: FontWeight.w700),
    ),
  );
}

class _ContainerRow extends StatelessWidget {
  const _ContainerRow({
    super.key,
    required this.container,
    required this.load,
    required this.busy,
    required this.onOpen,
    required this.onDatabase,
    required this.onAct,
  });

  final ServerContainer container;
  final ContainerLoad? load;
  final bool busy;
  final ValueChanged<ContainerView> onOpen;
  final VoidCallback onDatabase;
  final ValueChanged<ContainerAction> onAct;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final muted = TextStyle(color: c.muted, fontSize: 12);
    final (state, color) = switch (container.state) {
      ContainerState.running => (t.containerRunning, c.success),
      ContainerState.unhealthy => (t.containerUnhealthy, c.danger),
      ContainerState.paused => (t.containerPaused, c.muted),
      ContainerState.restarting => (t.containerRestarting, c.danger),
      ContainerState.stopped => (t.containerStopped, c.muted),
      ContainerState.removing => (t.containerRemoving, c.muted),
    };
    final isUp = const {ContainerState.running, ContainerState.unhealthy}.contains(container.state);
    final mayStop = isUp || const {ContainerState.paused, ContainerState.restarting}.contains(container.state);
    PopupMenuItem<VoidCallback> item(String key, IconData icon, String name, VoidCallback onChosen) => PopupMenuItem(
      key: ValueKey(key),
      value: onChosen,
      child: Row(
        children: [
          Icon(icon, size: 20, color: c.muted),
          const SizedBox(width: 14),
          Flexible(child: Text(name)),
        ],
      ),
    );
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsetsDirectional.only(start: 16, end: 4),
      title: Text(
        container.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textDirection: TextDirection.ltr,
        textAlign: Directionality.of(context) == TextDirection.rtl ? TextAlign.right : TextAlign.left,
        style: panelCode,
      ),
      subtitle: Text(state, style: muted.copyWith(color: color)),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (load case final load? when mayStop)
            Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (load.cpu case final cpu?)
                  Text(
                    '${(cpu * 100).toStringAsFixed(1)}%',
                    textDirection: TextDirection.ltr,
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                  ),
                Text(
                  formatSize(load.memory, Localizations.localeOf(context).toString()),
                  textDirection: TextDirection.ltr,
                  style: muted,
                ),
              ],
            ),
          if (isUp && container.database != null)
            IconButton(
              key: ValueKey('containerDatabase-${container.name}'),
              tooltip: t.openDatabase,
              icon: Icon(Icons.storage_rounded, size: 19, color: c.brand),
              visualDensity: VisualDensity.compact,
              onPressed: onDatabase,
            ),
          if (busy)
            const Padding(
              padding: EdgeInsets.all(14),
              child: SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else
            ActionMenuButton<VoidCallback>(
              key: ValueKey('containerActions-${container.name}'),
              tooltip: t.containerActions,
              iconSize: 20,
              iconColor: c.muted,
              onSelected: (chosen) => chosen(),
              itemBuilder: (context) => [
                item('containerLogs', Icons.article_outlined, t.containerLogs, () => onOpen(ContainerView.logs)),
                if (isUp)
                  item(
                    'containerTerminal',
                    Icons.terminal_rounded,
                    t.containerTerminal,
                    () => onOpen(ContainerView.shell),
                  ),
                if (mayStop) ...[
                  item(
                    'containerRestart',
                    Icons.refresh_rounded,
                    t.containerRestart,
                    () => onAct(ContainerAction.restart),
                  ),
                  item('containerStop', Icons.stop_rounded, t.containerStop, () => onAct(ContainerAction.stop)),
                ],
                if (container.state == ContainerState.stopped)
                  item(
                    'containerStart',
                    Icons.play_arrow_rounded,
                    t.containerStart,
                    () => onAct(ContainerAction.start),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
