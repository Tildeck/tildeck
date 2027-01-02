import 'dart:async';

import 'package:flutter/material.dart';
import 'package:tildeck_api/api.dart' as api;

import '../l10n/app_localizations.dart';
import '../sync/sync_server.dart';
import '../theme.dart';
import '../vault/when_unlocked.dart';
import 'account_page.dart';
import 'backup_destination_page.dart';
import 'file_texts.dart' show ltr;
import 'form_section.dart';
import 'key_editor.dart' show busyLabel, dialogProblem;
import 'name_dialog.dart';
import 'restore_page.dart';
import 'vault_screen.dart' show ErrorLine;

const mostBackupsKept = 1000;

String? backupProblemOf(AppLocalizations t, String? code) => switch (code) {
  'backup_unreachable' => t.backupUnreachable,
  'backup_sign_in_refused' => t.backupSignInRefused,
  'backup_certificate_refused' => t.backupCertificateRefused,
  'backup_host_key_changed' => t.backupHostKeyChanged,
  'backup_failed' => t.backupFailed,
  'backup_file_missing' => t.backupFileMissing,
  'backup_too_many_destinations' => t.backupTooMany,
  'backups_disabled' => t.backupsTurnedOff,
  'email_not_verified' => t.relayEmailNotConfirmed,
  _ => null,
};

String backupErrorText(AppLocalizations t, Object error) => switch (error) {
  SyncFailure(status: 401, code: 'unauthorized') => t.relaySignedOut,
  SyncFailure(:final code) => backupProblemOf(t, code) ?? accountErrorText(t, error),
  _ => accountErrorText(t, error),
};

String? backupCountProblem(AppLocalizations t, String text) {
  final count = int.tryParse(text.trim());
  return count == null || count < 1 || count > mostBackupsKept ? t.backupKeepInvalid(mostBackupsKept) : null;
}

class ServerBackups extends StatefulWidget {
  const ServerBackups({super.key, required this.services, this.refreshEvery = const Duration(seconds: 5)});

  final SyncServices services;
  final Duration refreshEvery;

  @override
  State<ServerBackups> createState() => _ServerBackupsState();
}

class _ServerBackupsState extends State<ServerBackups> {
  Timer? _timer;
  api.BackupOverview? _overview;
  Object? _failure;
  var _latest = 0;
  var _answered = 0;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(widget.refreshEvery, (_) {
      if (_answered == _latest) _load();
    });
    _load();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final vault = widget.services.vault;
    if (!vault.isUnlocked || vault.account == null) return;
    final request = ++_latest;
    api.BackupOverview? overview;
    Object? failure;
    try {
      overview = await widget.services.accounts.backups();
    } catch (e) {
      failure = e;
    }
    if (!mounted || request != _latest) return;
    if (failure is SyncFailure && !failure.unreachable) _timer?.cancel();
    setState(() {
      _answered = request;
      _overview = overview ?? _overview;
      _failure = failure;
    });
  }

  Future<void> _add() async {
    if (await showBackupDestinationPage(context, widget.services)) _load();
  }

  Future<void> _keep(api.BackupDestinationView destination) async {
    final t = AppLocalizations.of(context);
    final typed = await showNameDialog(
      context,
      title: t.backupKeepLabel,
      label: t.backupKeepLabel,
      initial: '${destination.keep}',
      problemWith: (text) => backupCountProblem(t, text),
    );
    if (typed == null || !mounted) return;
    try {
      await widget.services.accounts.keepBackups(destination.id, int.parse(typed));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(backupErrorText(t, e))));
    }
    if (mounted) _load();
  }

  Future<void> _remove(api.BackupDestinationView destination) async {
    final removed = await showDialog<bool>(
      context: context,
      builder: (_) => _RemoveDestination(services: widget.services, destination: destination),
    );
    if (removed == true && mounted) _load();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final overview = _overview, failure = _failure;
    if (failure is SyncFailure && failure.code == null && failure.missingOnServer) return const SizedBox.shrink();
    if (overview != null && !overview.enabled && overview.destinations.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FormSectionTitle(t.backupAutomatic, first: true),
        if (overview == null && failure == null)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Center(child: CircularProgressIndicator()),
          ),
        if (overview != null) ...[
          if (!overview.enabled) ErrorLine(t.backupsTurnedOff),
          if (overview.destinations.isEmpty)
            Text(t.backupNoDestinations, style: TextStyle(color: context.colors.muted)),
          for (final destination in overview.destinations) _tile(t, destination, enabled: overview.enabled),
        ],
        ErrorLine(failure == null ? null : backupErrorText(t, failure), key: const ValueKey('serverBackupsError')),
        if (overview?.enabled ?? false) ...[
          const SizedBox(height: 14),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.icon(
              key: const ValueKey('addBackupDestination'),
              onPressed: _add,
              icon: const Icon(Icons.add_rounded),
              label: Text(t.backupAddDestination),
            ),
          ),
        ],
        FormSectionTitle(t.backupFileTitle),
      ],
    );
  }

  Widget _tile(AppLocalizations t, api.BackupDestinationView destination, {required bool enabled}) {
    final c = context.colors;
    final problem = destination.error == null
        ? null
        : backupProblemOf(t, destination.error) ?? backupProblemOf(t, 'backup_failed');
    final last = destination.backedUpAt;
    Widget line(String text, Color color) => Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Text(text, style: TextStyle(color: color, fontSize: 13, height: 1.4)),
    );
    return Container(
      key: ValueKey('destination-${destination.id}'),
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 8, 6),
      decoration: BoxDecoration(
        color: c.panel,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.cardLine),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(Icons.backup_outlined, color: problem == null ? c.brand : c.danger),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(ltr(destination.place), style: const TextStyle(fontWeight: FontWeight.w700)),
                line(
                  '${destination.kind == api.BackupDestinationViewKindEnum.webdav ? 'WebDAV' : destination.kind.toJson().toUpperCase()} · '
                  '${last == null ? t.backupNotYet : t.backupLast(momentText(t, last))}',
                  c.muted,
                ),
                if (problem != null) line(problem, c.danger),
                if (destination.cleaningFailed) line(t.backupOldStay, c.danger),
                const SizedBox(height: 4),
                Wrap(
                  children: [
                    if (enabled) ...[
                      TextButton(
                        key: ValueKey('restoreFrom-${destination.id}'),
                        onPressed: last == null
                            ? null
                            : () => showRestorePage(context, widget.services, destination: destination),
                        child: Text(t.restoreButton),
                      ),
                      TextButton(
                        key: ValueKey('keepBackups-${destination.id}'),
                        onPressed: () => _keep(destination),
                        child: Text(t.backupKeeps(destination.keep)),
                      ),
                    ],
                    TextButton(
                      key: ValueKey('removeDestination-${destination.id}'),
                      onPressed: () => _remove(destination),
                      child: Text(t.removeDevice),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _RemoveDestination extends StatefulWidget {
  const _RemoveDestination({required this.services, required this.destination});

  final SyncServices services;
  final api.BackupDestinationView destination;

  @override
  State<_RemoveDestination> createState() => _RemoveDestinationState();
}

class _RemoveDestinationState extends State<_RemoveDestination> {
  var _working = false;
  String? _problem;

  Future<void> _remove() async {
    final t = AppLocalizations.of(context);
    setState(() {
      _working = true;
      _problem = null;
    });
    try {
      await widget.services.accounts.removeBackupDestination(widget.destination.id);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      if (e is SyncFailure && e.code == 'backup_destination_not_found') return Navigator.pop(context, true);
      setState(() {
        _working = false;
        _problem = backupErrorText(t, e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(t.backupRemoveTitle(ltr(widget.destination.place))),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [Text(t.backupRemoveBody), if (_problem case final problem?) dialogProblem(context, problem)],
        ),
      ),
      actions: [
        TextButton(onPressed: _working ? null : () => Navigator.pop(context, false), child: Text(t.cancel)),
        FilledButton(
          key: const ValueKey('confirmRemoveDestination'),
          style: FilledButton.styleFrom(backgroundColor: context.colors.danger),
          onPressed: _working ? null : _remove,
          child: busyLabel(_working, t.removeDevice),
        ),
      ],
    );
  }
}
