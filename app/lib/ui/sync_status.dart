import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../sync/sync_engine.dart';
import '../theme.dart';
import '../vault/vault.dart';
import 'account_page.dart';
import 'server_address_field.dart';

enum SyncState { notConnected, problem, syncing, waiting, synced }

SyncState syncStateOf(PersonalVault vault, SyncEngine engine) {
  if (vault.account == null) return SyncState.notConnected;
  if (engine.problem != null) return SyncState.problem;
  if (engine.lastSynced != null && vault.allVaults.every((v) => v.waitingChanges == 0)) return SyncState.synced;
  return engine.running ? SyncState.syncing : SyncState.waiting;
}

class _SyncStateBuilder extends StatelessWidget {
  const _SyncStateBuilder({required this.services, required this.builder});

  final SyncServices services;
  final Widget Function(BuildContext context, SyncState state, String text) builder;

  @override
  Widget build(BuildContext context) {
    final vault = services.vault, engine = services.engine;
    return ListenableBuilder(
      listenable: vault,
      builder: (context, _) => ListenableBuilder(
        listenable: Listenable.merge([engine, ...vault.sharedVaults]),
        builder: (context, _) {
          final t = AppLocalizations.of(context);
          final state = syncStateOf(vault, engine), account = vault.account;
          return builder(context, state, switch (state) {
            SyncState.notConnected => t.syncStateNotConnected,
            SyncState.problem => syncProblemText(t, engine.problem, account!)!,
            SyncState.syncing => t.syncing,
            SyncState.waiting => t.syncStateWaiting,
            SyncState.synced => t.syncedWith(serverName(account!.server)),
          });
        },
      ),
    );
  }
}

class SyncStatusButton extends StatelessWidget {
  const SyncStatusButton({super.key, required this.services, required this.onPressed, this.size, this.density});

  final SyncServices services;
  final VoidCallback onPressed;
  final double? size;
  final VisualDensity? density;

  @override
  Widget build(BuildContext context) => _SyncStateBuilder(
    services: services,
    builder: (context, state, text) => IconButton(
      key: const ValueKey('openSync'),
      tooltip: text,
      visualDensity: density,
      icon: SyncStateIcon(state, size: size, on: context.colors.desk, quiet: context.colors.deskMuted),
      onPressed: onPressed,
    ),
  );
}

class SyncStatusLine extends StatelessWidget {
  const SyncStatusLine({super.key, required this.services});

  final SyncServices services;

  @override
  Widget build(BuildContext context) => _SyncStateBuilder(
    services: services,
    builder: (context, state, text) {
      final c = context.colors;
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SyncStateIcon(state, size: 22, on: c.page, quiet: c.muted),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              key: const ValueKey('syncStatus'),
              style: TextStyle(fontWeight: FontWeight.w600, height: 1.4, color: c.ink),
            ),
          ),
        ],
      );
    },
  );
}

class SyncStateIcon extends StatelessWidget {
  const SyncStateIcon(this.state, {super.key, this.size, required this.on, required this.quiet});

  final SyncState state;
  final double? size;
  final Color on;
  final Color quiet;

  @override
  Widget build(BuildContext context) {
    final light = on.computeLuminance() > 0.5;
    final signal = light ? TildeckColors.light : TildeckColors.dark;
    final whole = size ?? IconTheme.of(context).size ?? 24;
    Widget cloudWith(Widget mark, Color color) => Stack(
      alignment: const Alignment(0, 0.25),
      children: [
        Icon(Icons.cloud_outlined, size: whole, color: color),
        mark,
      ],
    );
    return switch (state) {
      SyncState.notConnected => Icon(Icons.cloud_off_outlined, size: whole, color: quiet),
      SyncState.problem => cloudWith(
        Icon(Icons.priority_high_rounded, size: whole * 0.5, color: signal.danger),
        signal.danger,
      ),
      SyncState.syncing => cloudWith(_Turning(size: whole * 0.5, color: signal.brand), signal.brand),
      SyncState.waiting => Icon(Icons.cloud_upload_outlined, size: whole, color: quiet),
      SyncState.synced => Icon(Icons.cloud_done_outlined, size: whole, color: signal.success),
    };
  }
}

class _Turning extends StatefulWidget {
  const _Turning({required this.size, required this.color});

  final double size;
  final Color color;

  @override
  State<_Turning> createState() => _TurningState();
}

class _TurningState extends State<_Turning> with SingleTickerProviderStateMixin {
  late final _turn = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    MediaQuery.disableAnimationsOf(context) ? _turn.stop() : _turn.repeat();
  }

  @override
  void dispose() {
    _turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RotationTransition(
    turns: _turn,
    child: Icon(Icons.sync_rounded, size: widget.size, color: widget.color, textDirection: TextDirection.ltr),
  );
}
