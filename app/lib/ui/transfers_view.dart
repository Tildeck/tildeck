import 'package:flutter/material.dart';

import '../files/document_store.dart';
import '../files/entry.dart';
import '../files/files_platform.dart';
import '../files/transfers.dart';
import '../l10n/app_localizations.dart';
import '../theme.dart';
import 'file_dialogs.dart';
import 'file_texts.dart';
import 'terminal_panel.dart' show connectProblemText;

Future<void> _answer(BuildContext context, TransferCenter center, Transfer transfer) async {
  final question = transfer.question;
  if (question == null) return;
  final navigator = Navigator.of(context, rootNavigator: true);
  final dialog = DialogRoute<void>(
    context: context,
    builder: (_) => ConflictDialog(conflict: question, place: _place(context, transfer)),
  );
  void closeWithQuestion() {
    if (dialog.isActive && transfer.question != question && !question.answered) navigator.removeRoute(dialog);
  }

  center.addListener(closeWithQuestion);
  await navigator.push(dialog);
  center.removeListener(closeWithQuestion);
}

String _place(BuildContext context, Transfer transfer) =>
    transfer.toLabel.isEmpty ? AppLocalizations.of(context).thisComputer : transfer.toLabel;

class ConflictAsker extends StatefulWidget {
  const ConflictAsker({super.key, required this.center, this.about, required this.child});

  final TransferCenter center;
  final bool Function(Transfer transfer)? about;
  final Widget child;

  @override
  State<ConflictAsker> createState() => _ConflictAskerState();
}

class _ConflictAskerState extends State<ConflictAsker> {
  Conflict? _asked;

  @override
  void initState() {
    super.initState();
    widget.center.addListener(_look);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    Visibility.of(context);
    _look();
  }

  @override
  void dispose() {
    widget.center.removeListener(_look);
    super.dispose();
  }

  Transfer? get _waiting =>
      widget.center.transfers.where((t) => t.question != null && (widget.about?.call(t) ?? true)).firstOrNull;

  void _look() {
    final transfer = _waiting;
    if (transfer == null || transfer.question == _asked) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => _ask());
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _ask() async {
    final transfer = _waiting;
    final question = transfer?.question;
    if (!mounted || question == null || question == _asked) return;
    if (!Visibility.of(context) || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    _asked = question;
    await _answer(context, widget.center, transfer!);
    _look();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class TransferList extends StatelessWidget {
  const TransferList({super.key, required this.center, this.platform = const FilesPlatform(), this.shrinkWrap = false});

  final TransferCenter center;
  final FilesPlatform platform;
  final bool shrinkWrap;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: center,
    builder: (context, _) => ListView(
      shrinkWrap: shrinkWrap,
      padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 8, 10),
      children: [
        for (final transfer in center.transfers)
          _TransferRow(key: ObjectKey(transfer), center: center, transfer: transfer, platform: platform),
      ],
    ),
  );
}

class _TransferRow extends StatelessWidget {
  const _TransferRow({super.key, required this.center, required this.transfer, required this.platform});

  final TransferCenter center;
  final Transfer transfer;
  final FilesPlatform platform;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final tr = transfer;
    final here = tr.result != null && tr.state == TransferState.done && tr.to.isLocal;
    final small = TextStyle(fontSize: 12, color: c.muted);

    Future<void> use(Future<bool> Function() action) async {
      final problem = await problemWithResult(t, tr, action);
      if (problem == null || !context.mounted) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      if (ModalRoute.of(context) is ModalBottomSheetRoute) Navigator.pop(context);
      messenger?.showSnackBar(SnackBar(content: Text(problem)));
    }

    Widget button(String action, String tooltip, IconData icon, VoidCallback onPressed) => IconButton(
      key: ValueKey('$action-${tr.name}'),
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      icon: Icon(icon, size: 18),
      onPressed: onPressed,
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(
            switch (tr.direction) {
              TransferDirection.upload => Icons.upload_rounded,
              TransferDirection.download => Icons.download_rounded,
              TransferDirection.copy => Icons.swap_horiz_rounded,
            },
            size: 18,
            color: switch (tr.state) {
              TransferState.interrupted when tr.reconnecting => c.muted,
              TransferState.failed || TransferState.interrupted => c.danger,
              TransferState.done => c.success,
              _ => c.muted,
            },
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  tr.name,
                  textDirection: TextDirection.ltr,
                  textAlign: startOf(context),
                  overflow: TextOverflow.ellipsis,
                ),
                if (tr.state == TransferState.running || tr.state == TransferState.paused) ...[
                  const SizedBox(height: 4),
                  LinearProgressIndicator(
                    value: tr.state == TransferState.paused ? tr.progress ?? 0 : tr.progress,
                    minHeight: 3,
                    color: tr.state == TransferState.paused ? c.muted : null,
                  ),
                  const SizedBox(height: 3),
                ],
                _Status(transfer: tr, style: small),
              ],
            ),
          ),
          const SizedBox(width: 4),
          if (tr.question != null)
            FilledButton.tonal(
              key: ValueKey('answerTransfer-${tr.name}'),
              onPressed: () => _answer(context, center, tr),
              child: Text(t.transferAnswer),
            ),
          if (tr.canPause && tr.question == null)
            button('pauseTransfer', t.transferPause, Icons.pause_rounded, () => center.pause(tr)),
          if (tr.canResume)
            button('resumeTransfer', t.transferResume, Icons.play_arrow_rounded, () => center.resume(tr)),
          if (tr.canRetry) button('retryTransfer', t.tryAgain, Icons.refresh_rounded, () => center.resume(tr)),
          if (here && (!tr.entry.isDirectory || platform.hasLocalFiles) && !isRunnable(tr.name))
            button('openTransfer', t.open, Icons.open_in_new_rounded, () => use(() => platform.openResult(tr))),
          if (here && platform.hasLocalFiles)
            button(
              'showTransfer',
              t.showInFolder,
              Icons.folder_open_rounded,
              () => use(() => platform.showLocal(tr.result!)),
            ),
          if (here && tr.to is DocumentStore && !tr.entry.isDirectory)
            button('shareTransfer', t.shareFile, Icons.share_outlined, () => use(() => platform.shareResult(tr))),
          if (tr.canCancel)
            button('cancelTransfer', t.cancel, Icons.close_rounded, () => center.cancel(tr))
          else
            button('removeTransfer', t.removeFromList, Icons.close_rounded, () => center.remove(tr)),
        ],
      ),
    );
  }
}

class _Status extends StatelessWidget {
  const _Status({required this.transfer, required this.style});

  final Transfer transfer;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final locale = localeOf(context);
    final tr = transfer;
    final total = tr.total;
    final size = switch (tr.state) {
      TransferState.done => total == null ? null : ltr(formatSize(total, locale)),
      _ when total != null => t.sizeProgress(formatSize(tr.done, locale), formatSize(total, locale)),
      _ => null,
    };
    final (String? state, Color? color) = switch (tr.state) {
      TransferState.queued => (t.transferQueued, null),
      TransferState.running when tr.question != null => (t.transferAsks, c.brand),
      TransferState.running => (null, null),
      TransferState.paused => (t.transferPaused, null),
      TransferState.interrupted when tr.reconnection != null => (reconnectionText(t, tr.reconnection!), c.brand),
      TransferState.interrupted => (
        switch (tr.connectProblem) {
          final problem? => connectProblemText(t, problem),
          null => t.transferInterrupted,
        },
        c.danger,
      ),
      TransferState.done => (t.transferDone, c.success),
      TransferState.skipped => (t.transferSkipped, null),
      TransferState.cancelled => (t.transferCancelled, null),
      TransferState.failed when tr.files > 1 && tr.filesFailed > 0 => (
        t.transferFilesFailed(tr.filesFailed, fileProblemText(t, tr.problem ?? FileProblem.failed)),
        c.danger,
      ),
      TransferState.failed => (fileProblemText(t, tr.problem ?? FileProblem.failed), c.danger),
    };
    final showsSize = switch (tr.state) {
      TransferState.running || TransferState.paused || TransferState.interrupted || TransferState.done => true,
      _ => false,
    };
    final halfWritten = tr.active ? null : tr.halfWritten;
    final parts = [
      ?state,
      if (tr.files > 1 && tr.state != TransferState.cancelled) t.filesProgress(tr.filesDone, tr.files),
      if (showsSize && size != null) size,
      if (tr.speed case final speed?) t.transferSpeed(formatSize(speed, locale)),
      if (tr.timeLeft case final left?) formatTimeLeft(t, left),
      if (tr.toLabel.isNotEmpty) ltr(tr.toLabel),
      if (tr.leftOut > 0) t.itemsLeftOut(tr.leftOut),
      if (halfWritten != null) t.partlyReplaced(halfWritten),
      if (tr.leftover case final path?) t.partialLeft(path),
    ];
    return Text.rich(
      TextSpan(
        children: [
          for (final (i, text) in parts.indexed) ...[
            if (i > 0) const TextSpan(text: '  ·  '),
            TextSpan(
              text: text,
              style: i == 0 && state != null ? TextStyle(color: color, fontWeight: FontWeight.w600) : null,
            ),
          ],
        ],
      ),
      style: style,
      maxLines: tr.active ? 2 : 4,
      overflow: TextOverflow.ellipsis,
    );
  }
}

class TransfersPanel extends StatelessWidget {
  const TransfersPanel({super.key, required this.center, this.platform = const FilesPlatform()});

  final TransferCenter center;
  final FilesPlatform platform;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return ListenableBuilder(
      listenable: center,
      builder: (context, _) => center.transfers.isEmpty
          ? const SizedBox.shrink()
          : Container(
              constraints: const BoxConstraints(maxHeight: 210),
              decoration: BoxDecoration(
                color: c.surface,
                border: Border(top: BorderSide(color: c.line)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _TransfersTitle(center: center, title: t.transfersTitle),
                  Flexible(
                    child: TransferList(center: center, platform: platform, shrinkWrap: true),
                  ),
                ],
              ),
            ),
    );
  }
}

class _TransfersTitle extends StatelessWidget {
  const _TransfersTitle({required this.center, required this.title});

  final TransferCenter center;
  final String title;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsetsDirectional.fromSTEB(16, 6, 8, 0),
    child: SizedBox(
      height: 36,
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
          if (center.hasEnded)
            TextButton(
              key: const ValueKey('clearTransfers'),
              onPressed: center.clearEnded,
              child: Text(AppLocalizations.of(context).clearFinished),
            ),
        ],
      ),
    ),
  );
}

class TransferStrip extends StatelessWidget {
  const TransferStrip({super.key, required this.center, this.platform = const FilesPlatform(), this.always = false});

  final TransferCenter center;
  final FilesPlatform platform;

  final bool always;

  static Future<void> open(
    BuildContext context,
    TransferCenter center, {
    FilesPlatform platform = const FilesPlatform(),
  }) => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 640),
    builder: (context) => ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.7),
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListenableBuilder(
              listenable: center,
              builder: (context, _) =>
                  _TransfersTitle(center: center, title: AppLocalizations.of(context).transfersTitle),
            ),
            Flexible(
              child: TransferList(center: center, platform: platform, shrinkWrap: true),
            ),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return ListenableBuilder(
      listenable: center,
      builder: (context, _) {
        final active = center.active;
        final reconnection = center.transfers.map((tr) => tr.reconnection).nonNulls.firstOrNull;
        final cut = center.transfers.where((tr) => tr.state == TransferState.interrupted && !tr.reconnecting).length;
        final failed = center.transfers.where((tr) => tr.state == TransferState.failed).length;
        if (active.isEmpty &&
            reconnection == null &&
            cut == 0 &&
            failed == 0 &&
            !(always && center.transfers.isNotEmpty)) {
          return const SizedBox.shrink();
        }
        final total = active.fold<int>(0, (sum, tr) => sum + (tr.total ?? 0));
        final done = active.fold<int>(0, (sum, tr) => sum + tr.done);
        final speed = active.fold<int>(0, (sum, tr) => sum + (tr.speed ?? 0));
        final asks = center.waitingForAnswer != null;
        final alarm = !asks && active.isEmpty && cut + failed > 0;
        final text = [
          if (asks) t.transferAsks else if (active.isNotEmpty) t.transfersRunning(active.length),
          if (speed > 0) t.transferSpeed(formatSize(speed, localeOf(context))),
          if (reconnection != null) reconnectingShort(t, reconnection),
          if (cut > 0) t.transfersInterrupted(cut),
          if (failed > 0) t.transfersFailed(failed),
          if (active.isEmpty && reconnection == null && cut == 0 && failed == 0)
            t.transfersAllDone(center.transfers.length),
        ].join('  ·  ');
        return Material(
          color: c.surface,
          child: InkWell(
            key: const ValueKey('transferStrip'),
            onTap: () => open(context, center, platform: platform),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (active.isEmpty)
                  Divider(height: 1, color: c.line)
                else
                  LinearProgressIndicator(value: total == 0 ? null : (done / total).clamp(0, 1), minHeight: 2),
                Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 12, 8),
                  child: Row(
                    children: [
                      Icon(
                        alarm ? Icons.error_outline_rounded : Icons.swap_vert_rounded,
                        size: 18,
                        color: alarm ? c.danger : c.brand,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          text,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 13, color: alarm ? c.danger : c.ink, fontWeight: FontWeight.w600),
                        ),
                      ),
                      Icon(Icons.expand_less_rounded, size: 20, color: c.muted),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
