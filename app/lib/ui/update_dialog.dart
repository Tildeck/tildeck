import 'dart:io';

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../platform/open_link.dart';
import '../theme.dart';
import '../update_installer.dart';
import '../updates.dart' show releasesPage;
import 'file_texts.dart';

typedef OpenWork = ({List<String> connections, List<String> unsaved});

typedef AppClosing = ({OpenWork Function() openWork, Future<void> Function() windDown, Future<void> Function() leave});

Future<void> showUpdateDialog(
  BuildContext context, {
  required UpdateInstaller installer,
  required ReleaseSetup setup,
  required AppClosing closing,
  OpenLink openLink = openLinkOutside,
}) => showDialog<void>(
  context: context,
  barrierDismissible: false,
  builder: (_) => _UpdateDialog(installer: installer, setup: setup, closing: closing, openLink: openLink),
);

class _UpdateDialog extends StatefulWidget {
  const _UpdateDialog({required this.installer, required this.setup, required this.closing, required this.openLink});

  final UpdateInstaller installer;
  final ReleaseSetup setup;
  final AppClosing closing;
  final OpenLink openLink;

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  var _received = 0;
  File? _file;
  OpenWork? _interrupted;
  UpdateProblem? _problem;
  var _starting = false;

  bool get _open => mounted && ModalRoute.of(context)!.isActive;

  @override
  void initState() {
    super.initState();
    _download();
  }

  @override
  void dispose() {
    final unused = _file;
    if (unused != null && !_starting) widget.installer.discard(unused).ignore();
    super.dispose();
  }

  Future<void> _download() async {
    setState(() {
      _problem = null;
      _received = 0;
    });
    try {
      final file = await widget.installer.download(
        widget.setup,
        onProgress: (received) {
          if (_open) setState(() => _received = received);
        },
        stopped: () => !_open,
      );
      if (!_open) return await widget.installer.discard(file);
      _file = file;
      final open = widget.closing.openWork();
      if (open.connections.isEmpty && open.unsaved.isEmpty) return await _install();
      setState(() => _interrupted = open);
    } on UpdateException catch (e) {
      if (_open) setState(() => _problem = e.problem);
    }
  }

  Future<void> _install() async {
    setState(() => _starting = true);
    final file = _file!;
    try {
      await _windDown(file);
      await widget.installer.start(file, widget.setup);
      await widget.closing.leave();
    } on UpdateException catch (e) {
      if (!mounted) return;
      setState(() {
        _file = null;
        _interrupted = null;
        _starting = false;
        _problem = e.problem;
      });
    }
  }

  Future<void> _windDown(File file) async {
    try {
      await widget.closing.windDown();
    } catch (_) {
      await widget.installer.discard(file);
      throw const UpdateException(UpdateProblem.notSaved);
    }
  }

  Widget _list(String title, List<String> names) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SizedBox(height: 14),
      Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
      const SizedBox(height: 4),
      for (final name in names)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Text(name, overflow: TextOverflow.ellipsis),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final locale = localeOf(context);
    final ReleaseSetup(:version, :size) = widget.setup;
    final problem = _problem;
    final open = _interrupted;
    final asks = open != null && !_starting;
    String amount(int bytes) => formatSize(bytes, locale);
    return PopScope(
      canPop: !_starting,
      child: AlertDialog(
        title: Text(asks ? t.updateCloseTitle : t.updateTitle(version)),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (problem != null)
                  Text(
                    switch (problem) {
                      UpdateProblem.download => t.updateDownloadFailed,
                      UpdateProblem.mismatch => t.updateMismatch,
                      UpdateProblem.notSaved => t.fileNotSaved,
                      UpdateProblem.notStarted => t.updateNotStarted,
                    },
                    key: const ValueKey('updateProblem'),
                    style: TextStyle(color: c.danger, height: 1.45),
                  )
                else ...[
                  Text(t.updateReopens(version), style: const TextStyle(height: 1.45)),
                  if (asks) ...[
                    if (open.connections.isNotEmpty) _list(t.updateCloses, open.connections),
                    if (open.unsaved.isNotEmpty) _list(t.updateLosesEdits, open.unsaved),
                  ] else ...[
                    const SizedBox(height: 18),
                    LinearProgressIndicator(value: _starting ? null : _received / size),
                    const SizedBox(height: 8),
                    Text(
                      _starting ? t.updateStarting : t.sizeProgress(amount(_received), amount(size)),
                      key: const ValueKey('updateProgress'),
                      style: TextStyle(color: c.muted, fontSize: 13),
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey('cancelUpdate'),
            onPressed: _starting ? null : () => Navigator.pop(context),
            child: Text(problem == null ? t.cancel : t.close),
          ),
          if (problem != null) ...[
            TextButton(
              onPressed: () => showLink(context, releasesPage, open: widget.openLink),
              child: Text(t.openReleases),
            ),
            FilledButton(key: const ValueKey('retryUpdate'), onPressed: _download, child: Text(t.tryAgain)),
          ] else if (asks)
            FilledButton(
              key: const ValueKey('closeAndUpdate'),
              autofocus: true,
              onPressed: _install,
              child: Text(t.updateCloseAction),
            ),
        ],
      ),
    );
  }
}
