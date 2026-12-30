import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';
import '../ssh/containers.dart';
import '../ssh/server_monitor.dart';
import '../ssh/server_usage.dart';
import '../ssh/terminal_session.dart';
import '../theme.dart';
import 'file_texts.dart' show formatSize, ltr;
import 'containers_view.dart';
import 'disk_scan_view.dart';
import 'panel_parts.dart';
import 'search_box.dart';
import 'usage_graph.dart';

class UsageSummary extends StatefulWidget {
  const UsageSummary({super.key, required this.monitor, required this.style, this.onTap});

  final ServerMonitor monitor;
  final TextStyle style;
  final VoidCallback? onTap;

  @override
  State<UsageSummary> createState() => _UsageSummaryState();
}

class _UsageSummaryState extends State<UsageSummary> {
  @override
  void initState() {
    super.initState();
    widget.monitor.watch(this, UsagePart.totals);
  }

  @override
  void dispose() {
    widget.monitor.unwatch(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.monitor,
    builder: (context, _) {
      final ServerMonitor(:cpu, :memory, :disks, :ended) = widget.monitor;
      if (ended || cpu == null || memory == null) return const SizedBox.shrink();
      final t = AppLocalizations.of(context);
      return Tooltip(
        message: t.usageTitle,
        child: InkWell(
          key: const ValueKey('usageSummary'),
          canRequestFocus: false,
          borderRadius: BorderRadius.circular(6),
          onTap: widget.onTap,
          child: Container(
            height: double.infinity,
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            margin: const EdgeInsets.only(right: 6),
            child: Row(
              textDirection: TextDirection.ltr,
              spacing: 10,
              children: [
                for (final (name, share) in [
                  (t.usageCpu, cpu),
                  (t.usageRam, memory.used / memory.total),
                  for (final disk in disks)
                    if (disk.mount == '/') (t.usageDisk, _shareOf(disk)),
                ])
                  Text('$name ${percentText(share)}', textDirection: TextDirection.ltr, style: widget.style),
              ],
            ),
          ),
        ),
      );
    },
  );
}

double _shareOf(DiskUse disk) => disk.used / (disk.used + disk.free);

Future<void> showServerUsage(
  BuildContext context,
  TerminalSession session, {
  required OpenContainer onContainer,
  required ValueChanged<ServerContainer> onDatabase,
  required ValueChanged<String> onFiles,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (context) => SafeArea(
    child: Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.72,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(20, 0, 20, 8),
              child: Text(AppLocalizations.of(context).usageTitle, style: Theme.of(context).textTheme.titleLarge),
            ),
            Expanded(
              child: ScaffoldMessenger(
                child: Scaffold(
                  backgroundColor: Colors.transparent,
                  resizeToAvoidBottomInset: false,
                  body: ServerUsage(
                    session: session,
                    onContainer: (container, view) {
                      Navigator.pop(context);
                      onContainer(container, view);
                    },
                    onDatabase: (container) {
                      Navigator.pop(context);
                      onDatabase(container);
                    },
                    onFiles: (folder) {
                      Navigator.pop(context);
                      onFiles(folder);
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  ),
);

class ServerUsage extends StatelessWidget {
  const ServerUsage({
    super.key,
    required this.session,
    required this.onContainer,
    required this.onDatabase,
    required this.onFiles,
  });

  final TerminalSession session;
  final OpenContainer onContainer;
  final ValueChanged<ServerContainer> onDatabase;
  final ValueChanged<String> onFiles;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) => switch (session.usage) {
      final monitor? => _MonitorView(
        key: ObjectKey(monitor),
        monitor: monitor,
        containers: session.containers,
        onContainer: onContainer,
        onDatabase: onDatabase,
        onFiles: onFiles,
      ),
      null => PanelNote(AppLocalizations.of(context).usageEnded),
    },
  );
}

class _MonitorView extends StatefulWidget {
  const _MonitorView({
    super.key,
    required this.monitor,
    required this.containers,
    required this.onContainer,
    required this.onDatabase,
    required this.onFiles,
  });

  final ServerMonitor monitor;
  final ContainerMonitor? containers;
  final OpenContainer onContainer;
  final ValueChanged<ServerContainer> onDatabase;
  final ValueChanged<String> onFiles;

  @override
  State<_MonitorView> createState() => _MonitorViewState();
}

class _MonitorViewState extends State<_MonitorView> {
  var _byMemory = false;
  var _query = '';

  ServerMonitor get _monitor => widget.monitor;

  @override
  void initState() {
    super.initState();
    _monitor
      ..watch(this, _monitor.chosenPart)
      ..onRefused = _sayRefused;
  }

  @override
  void dispose() {
    _monitor
      ..unwatch(this)
      ..onRefused = null;
    super.dispose();
  }

  void _sayRefused(ListeningPort port) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(AppLocalizations.of(context).tunnelRefused(port.port))));

  void _show(UsagePart part) {
    setState(() {
      _monitor.chosenPart = part;
      _query = '';
    });
    _monitor.watch(this, part);
  }

  void _scan(DiskUse disk, {bool again = false}) => setState(() {
    if (again || _monitor.scan?.disk.mount != disk.mount) _monitor.scanDisk(disk);
    _monitor.showsScan = true;
    _query = '';
  });

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _monitor,
    builder: (context, _) {
      if (_monitor.scan case final scan? when _monitor.showsScan) {
        return DiskScanView(
          key: ObjectKey(scan),
          scan: scan,
          onBack: () => setState(() => _monitor.showsScan = false),
          onStop: () => setState(_monitor.dropScan),
          onAgain: () => _scan(
            _monitor.disks.where((disk) => disk.mount == scan.disk.mount).firstOrNull ?? scan.disk,
            again: true,
          ),
          onFiles: widget.onFiles,
        );
      }
      final t = AppLocalizations.of(context);
      final part = _monitor.ended ? UsagePart.ports : _monitor.chosenPart;
      return CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_monitor.ended)
                    PanelNote(t.usageEnded)
                  else ...[
                    _totals(context),
                    const SizedBox(height: 14),
                    SegmentedButton<UsagePart>(
                      key: const ValueKey('usageParts'),
                      showSelectedIcon: false,
                      segments: [
                        ButtonSegment(value: UsagePart.processes, label: Text(t.processesTitle)),
                        ButtonSegment(value: UsagePart.ports, label: Text(t.portsTitle)),
                        if (widget.containers != null)
                          ButtonSegment(value: UsagePart.containers, label: Text(t.containersTitle)),
                      ],
                      selected: {part},
                      onSelectionChanged: (chosen) => _show(chosen.single),
                    ),
                    if (part == UsagePart.processes) ...[
                      const SizedBox(height: 10),
                      SearchBox(
                        fieldKey: const ValueKey('searchProcesses'),
                        hint: t.searchProcesses,
                        onChanged: (query) => setState(() => _query = query),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        children: [
                          for (final (byMemory, name) in [(false, t.usageCpu), (true, t.usageMemory)])
                            ChoiceChip(
                              key: ValueKey('orderBy-${byMemory ? 'memory' : 'cpu'}'),
                              label: Text(name),
                              showCheckmark: false,
                              selected: _byMemory == byMemory,
                              onSelected: (_) => setState(() => _byMemory = byMemory),
                            ),
                        ],
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
          switch (part) {
            UsagePart.containers when widget.containers != null => ContainersView(
              key: ObjectKey(widget.containers),
              monitor: widget.containers!,
              onOpen: widget.onContainer,
              onDatabase: widget.onDatabase,
            ),
            UsagePart.ports => _ports(t),
            _ => _processes(t),
          },
          const SliverPadding(padding: EdgeInsets.only(bottom: 12)),
        ],
      );
    },
  );

  Widget _totals(BuildContext context) {
    final t = AppLocalizations.of(context);
    final locale = Localizations.localeOf(context).toString();
    final c = context.colors;
    final ServerMonitor(:cpu, :memory, :disks, :samples) = _monitor;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 14,
          children: [
            Expanded(
              child: _Total(
                name: t.usageCpu,
                share: cpu,
                child: UsageGraph(key: const ValueKey('cpuGraph'), samples: samples, of: (sample) => sample.cpu),
              ),
            ),
            Expanded(
              child: _Total(
                name: t.usageMemory,
                share: memory == null ? null : memory.used / memory.total,
                details: memory == null
                    ? null
                    : t.usageOf(ltr(formatSize(memory.used, locale)), ltr(formatSize(memory.total, locale))),
                child: UsageGraph(key: const ValueKey('memoryGraph'), samples: samples, of: (sample) => sample.memory),
              ),
            ),
          ],
        ),
        for (final disk in disks) ...[
          const SizedBox(height: 12),
          _Total(
            key: ValueKey('disk-${disk.mount}'),
            name: disk.mount == '/' ? t.usageDisk : ltr(disk.mount),
            share: _shareOf(disk),
            action: t.scanDisk,
            onTap: () => _scan(disk),
            details: t.usageFree(ltr(formatSize(disk.free, locale))),
            child: LinearProgressIndicator(
              value: _shareOf(disk),
              minHeight: 6,
              color: c.brand,
              backgroundColor: c.brand.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ],
      ],
    );
  }

  Widget _processes(AppLocalizations t) {
    final all = _monitor.processes;
    if (all == null) return const SliverToBoxAdapter(child: SizedBox.shrink());
    int compare(ServerProcess a, ServerProcess b) {
      final byCpu = b.cpu.compareTo(a.cpu), byMemory = b.memory.compareTo(a.memory);
      final (first, second) = _byMemory ? (byMemory, byCpu) : (byCpu, byMemory);
      return first != 0
          ? first
          : second != 0
          ? second
          : a.pid.compareTo(b.pid);
    }

    final shown = [
      for (final process in all)
        if (matchesWords(_query, [
          process.name,
          '${process.pid}',
          process.owner?.user ?? '',
          process.owner?.command ?? '',
        ]))
          process,
    ]..sort(compare);
    if (shown.isEmpty) return SliverToBoxAdapter(child: PanelNote(t.noMatches));
    return SliverList.builder(
      itemCount: shown.length,
      itemBuilder: (context, i) =>
          _ProcessRow(key: ValueKey('process-${shown[i].pid}'), process: shown[i], onEnd: () => _endProcess(shown[i])),
    );
  }

  Future<void> _endProcess(ServerProcess process) async {
    final t = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final monitor = _monitor;
    final name = ltr(process.name);
    final agreed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t.endProcessQuestion(name)),
        content: Text(t.endProcessDetails(process.pid, ltr(process.owner?.user ?? process.name))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t.cancel)),
          FilledButton(
            key: const ValueKey('confirmEndProcess'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(t.endProcess),
          ),
        ],
      ),
    );
    if (agreed != true) return;
    final problem = switch (await monitor.end(process)) {
      EndOutcome.sent => null,
      EndOutcome.refused => t.processNotAllowed(name),
      EndOutcome.gone => t.processGone(name),
      EndOutcome.unknown => t.processUnknown(name),
    };
    if (problem != null && messenger.mounted) messenger.showSnackBar(SnackBar(content: Text(problem)));
  }

  Widget _ports(AppLocalizations t) {
    final listed = _monitor.ports;
    final open = [for (final tunnel in _monitor.tunnels) tunnel.port];
    final shown = _monitor.ended ? open : {...?listed, ...open}.toList()
      ..sort((a, b) => a.port.compareTo(b.port));
    if (shown.isEmpty) return SliverToBoxAdapter(child: listed == null || _monitor.ended ? null : PanelNote(t.noPorts));
    return SliverList.builder(
      itemCount: shown.length,
      itemBuilder: (context, i) => _PortRow(
        key: ValueKey('port-${shown[i].port}-${shown[i].destination}'),
        port: shown[i],
        tunnel: _monitor.tunnelTo(shown[i]),
        onOpen: _monitor.isOpening(shown[i]) ? null : () => _openTunnel(shown[i]),
        onClose: _monitor.closeTunnel,
      ),
    );
  }

  Future<void> _openTunnel(ListeningPort port) async {
    final t = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    if (await _monitor.openTunnel(port) || !messenger.mounted) return;
    messenger.showSnackBar(SnackBar(content: Text(t.tunnelFailed(port.port))));
  }
}

class _Total extends StatelessWidget {
  const _Total({
    super.key,
    required this.name,
    required this.share,
    required this.child,
    this.details,
    this.action,
    this.onTap,
  });

  final String name;
  final double? share;
  final String? details;
  final Widget child;
  final String? action;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final muted = TextStyle(color: context.colors.muted, fontSize: 12);
    final total = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 4,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(name, style: muted, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            Text(
              share == null ? '' : percentText(share!),
              textDirection: TextDirection.ltr,
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
            ),
            if (onTap != null) Icon(Icons.chevron_right_rounded, size: 18, color: context.colors.muted),
          ],
        ),
        child,
        if (details case final details?) Text(details, style: muted, maxLines: 1, overflow: TextOverflow.ellipsis),
      ],
    );
    return onTap == null
        ? total
        : Tooltip(
            message: action,
            child: InkWell(borderRadius: BorderRadius.circular(6), onTap: onTap, child: total),
          );
  }
}

class _ProcessRow extends StatelessWidget {
  const _ProcessRow({super.key, required this.process, required this.onEnd});

  final ServerProcess process;
  final VoidCallback onEnd;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final muted = TextStyle(color: context.colors.muted, fontSize: 12);
    final toStart = Directionality.of(context) == TextDirection.rtl ? TextAlign.right : TextAlign.left;
    final owner = process.owner;
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsetsDirectional.only(start: 16, end: 4),
      title: Text(
        process.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textDirection: TextDirection.ltr,
        textAlign: toStart,
        style: panelCode,
      ),
      subtitle: Text(
        owner == null ? '${process.pid}' : '${owner.user}  ${owner.command}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textDirection: TextDirection.ltr,
        textAlign: toStart,
        style: muted,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '${(process.cpu * 100).toStringAsFixed(1)}%',
                textDirection: TextDirection.ltr,
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
              ),
              Text(
                formatSize(process.memory, Localizations.localeOf(context).toString()),
                textDirection: TextDirection.ltr,
                style: muted,
              ),
            ],
          ),
          IconButton(
            key: ValueKey('endProcess-${process.pid}'),
            tooltip: t.endProcess,
            iconSize: 20,
            visualDensity: VisualDensity.compact,
            color: context.colors.muted,
            icon: const Icon(Icons.close_rounded),
            onPressed: onEnd,
          ),
        ],
      ),
    );
  }
}

class _PortRow extends StatelessWidget {
  const _PortRow({super.key, required this.port, required this.tunnel, required this.onOpen, required this.onClose});

  final ListeningPort port;
  final ServerTunnel? tunnel;
  final VoidCallback? onOpen;
  final ValueChanged<ServerTunnel> onClose;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final tunnel = this.tunnel;
    final reach = switch (port.reach) {
      PortReach.everywhere => t.portEverywhere,
      PortReach.server => t.portOnServer,
      PortReach.address => ltr(port.address),
    };
    Widget action(String key, String name, IconData icon, VoidCallback? onPressed) => IconButton(
      key: ValueKey('$key-${port.port}'),
      tooltip: name,
      iconSize: 20,
      visualDensity: VisualDensity.compact,
      color: c.muted,
      icon: Icon(icon),
      onPressed: onPressed,
    );
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsetsDirectional.only(start: 16, end: 4),
      title: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: ltr('${port.port}'),
              style: panelCode.copyWith(fontWeight: FontWeight.w700),
            ),
            if (port.program case final program?) TextSpan(text: '  ${ltr(program)}'),
          ],
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: tunnel == null
          ? Text(reach, style: TextStyle(color: c.muted, fontSize: 12))
          : Text(ltr(tunnel.address), style: panelCode.copyWith(color: c.success, fontSize: 12)),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: tunnel == null
            ? [action('openTunnel', t.openTunnel, Icons.login_rounded, onOpen)]
            : [
                action('copyTunnel', t.copyAddress, Icons.copy_rounded, () {
                  Clipboard.setData(ClipboardData(text: tunnel.address));
                  ScaffoldMessenger.of(
                    context,
                  ).showSnackBar(SnackBar(content: Text(t.copied), duration: const Duration(seconds: 1)));
                }),
                action('closeTunnel', t.closeTunnel, Icons.stop_circle_outlined, () => onClose(tunnel)),
              ],
      ),
    );
  }
}
