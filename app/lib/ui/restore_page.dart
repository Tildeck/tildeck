import 'dart:io' show FileSystemException;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:tildeck_api/api.dart' as api;

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/backup.dart';
import '../vault/models.dart';
import '../vault/restoration.dart';
import '../vault/when_unlocked.dart';
import 'account_page.dart';
import 'backup_page.dart' show backupProblemText;
import 'file_texts.dart';
import 'form_section.dart';
import 'item_card.dart';
import 'key_editor.dart' show busyLabel;
import 'page_or_dialog.dart';
import 'server_backups.dart';
import 'vault_screen.dart' show ErrorLine;
import 'vault_transfer_parts.dart';

Future<void> showRestorePage(
  BuildContext context,
  SyncServices services, {
  required api.BackupDestinationView destination,
}) => showPageOrDialog<void>(
  context,
  ({required asDialog}) => _RestorePage(services: services, destination: destination, asDialog: asDialog),
);

class _RestorePage extends StatefulWidget {
  const _RestorePage({required this.services, required this.destination, required this.asDialog});

  final SyncServices services;
  final api.BackupDestinationView destination;
  final bool asDialog;

  @override
  State<_RestorePage> createState() => _RestorePageState();
}

class _RestorePageState extends State<_RestorePage> {
  late final _vault = widget.services.vault;

  List<api.BackupFileView>? _files;
  api.BackupFileView? _opened;
  ({List<VaultEntry> entries, int unreadable})? _backup;
  Restoration? _restoration;
  var _chosen = <String>{};
  var _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _vault.addListener(_onVault);
    _list();
  }

  @override
  void dispose() {
    _vault.removeListener(_onVault);
    super.dispose();
  }

  void _onVault() {
    if (_busy) return;
    setState(_vault.isUnlocked ? _compare : _close);
  }

  void _close() {
    _opened = null;
    _backup = null;
    _restoration = null;
    _chosen = {};
  }

  void _compare() {
    final backup = _backup;
    if (backup == null) return;
    final before = {for (final item in _restoration?.items ?? const <RestoreItem>[]) item.id: item.here};
    final restoration = _restoration = Restoration(_vault, backup.entries);
    _chosen = {
      for (final item in restoration.items)
        if (_chosen.contains(item.id) && listEquals(item.here, before[item.id])) item.id,
    };
  }

  Future<void> _run(Future<void> Function(AppLocalizations t) work) async {
    final t = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await work(t);
    } on BackupException catch (e) {
      _error = backupProblemText(t, e.problem);
    } on FileSystemException {
      _error = t.backupNotRestored;
    } catch (e) {
      _error = backupErrorText(t, e);
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _vault.isUnlocked ? _compare() : _close();
    });
  }

  Future<void> _list() async {
    await Future<void>.value();
    if (!mounted) return;
    await _run((_) async => _files = await widget.services.accounts.backupFiles(widget.destination.id));
  }

  Future<void> _open(api.BackupFileView file) => _run((_) async {
    final content = await widget.services.accounts.backupFile(widget.destination.id, file.id);
    if (!mounted || !_vault.isUnlocked) return;
    _backup = readOwnBackup(_vault, content);
    _opened = file;
    _chosen = {};
  });

  Future<void> _restore(Restoration restoration) => _run((t) async {
    final restored = await restoration.restore(restoration.items.where((item) => _chosen.contains(item.id)));
    _chosen = {};
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t.backupRestored(restored))));
  });

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final restoration = _restoration, opened = _opened;
    final title = opened == null ? t.restoreButton : momentText(t, opened.createdAt);
    return PopScope(
      canPop: opened == null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !_busy) setState(_close);
      },
      child: Scaffold(
        appBar: pageOrDialogBar(context, title, asDialog: widget.asDialog),
        body: !_vault.isUnlocked
            ? const SizedBox.shrink()
            : restoration != null
            ? _comparison(t, restoration)
            : _fileList(t),
      ),
    );
  }

  Widget _fileList(AppLocalizations t) {
    final files = _files;
    if (files != null && files.isEmpty) return EmptyPage(text: t.backupNotYet);
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        ErrorLine(_error, key: const ValueKey('restoreError')),
        if (_busy) const LinearProgressIndicator(),
        for (final file in files ?? const <api.BackupFileView>[])
          ListTile(
            key: ValueKey('backupFile-${file.id}'),
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.history_rounded, color: context.colors.brand),
            title: Text(momentText(t, file.createdAt)),
            subtitle: Text(formatSize(file.size, localeOf(context))),
            onTap: _busy ? null : () => _open(file),
          ),
      ],
    );
  }

  Widget _comparison(AppLocalizations t, Restoration restoration) {
    final items = restoration.items;
    final unreadable = _backup!.unreadable;
    final chosen = _chosen;
    final along = restoration.withNeeded(items.where((item) => chosen.contains(item.id)));
    final count = items.where((item) => along.contains(item.id)).length;
    final sections = <String, List<RestoreItem>>{};
    for (final item in items) {
      (sections[_sectionOf(t, item)] ??= []).add(item);
    }
    final nameOf = _names();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
            children: [
              ErrorLine(_error, key: const ValueKey('restoreError')),
              if (unreadable > 0) ErrorLine(t.backupUnreadable(unreadable), key: const ValueKey('backupUnreadable')),
              if (items.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 24),
                  child: Text(t.backupNothingToRestore, textAlign: TextAlign.center),
                )
              else
                CheckboxListTile(
                  key: const ValueKey('restoreAll'),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(t.selectAll, style: const TextStyle(fontWeight: FontWeight.w700)),
                  tristate: true,
                  value: count == 0 ? false : (count == items.length ? true : null),
                  onChanged: _busy
                      ? null
                      : (_) =>
                            setState(() => _chosen = count == items.length ? {} : {for (final item in items) item.id}),
                ),
              for (final MapEntry(key: title, value: inSection) in sections.entries) ...[
                FormSectionTitle(title),
                for (final item in inSection)
                  CheckboxListTile(
                    key: ValueKey('restore-${item.id}'),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    secondary: Icon(
                      item.isSettings ? Icons.tune_rounded : entryIconOf(item.entry),
                      size: 20,
                      color: context.colors.muted,
                    ),
                    title: Text(item.isSettings ? t.settingsTitle : joinedNames([nameOf(item.entry)])),
                    subtitle: Text(
                      !chosen.contains(item.id) && along.contains(item.id)
                          ? t.backupNeeded
                          : item.isDeleted
                          ? t.backupDeletedSince
                          : t.backupChangedSince,
                    ),
                    value: along.contains(item.id),
                    onChanged: _busy || !chosen.contains(item.id) && along.contains(item.id)
                        ? null
                        : (on) => setState(() => on! ? _chosen.add(item.id) : _chosen.remove(item.id)),
                  ),
              ],
            ],
          ),
        ),
        if (items.isNotEmpty)
          FormFooter(
            children: [
              FilledButton(
                key: const ValueKey('restoreChosen'),
                onPressed: _busy || count == 0 ? null : () => _restore(restoration),
                child: busyLabel(_busy, t.restoreButton),
              ),
            ],
          ),
      ],
    );
  }

  String Function(VaultEntry entry) _names() {
    final backup = {for (final entry in _backup!.entries) entry.id: entry};
    String nameOf(String id) => switch (_vault.entry<VaultEntry>(id) ?? backup[id]) {
      HostEntry(:final name) || GroupEntry(:final name) => name,
      _ => '',
    };
    return (entry) => switch (entry) {
      DatabaseEntry(:final username, :final hostId, :final database) => '$username@${nameOf(hostId)}/$database',
      CloudLinkEntry(:final provider, :final groupId) => '${provider.title} (${nameOf(groupId)})',
      FavoriteFolderEntry(:final server, :final path) => '$server · $path',
      _ => entryNameOf(entry),
    };
  }

  static String _sectionOf(AppLocalizations t, RestoreItem item) => switch (item.entry) {
    HostEntry() => t.hostsTitle,
    GroupEntry() => t.usedByGroups,
    KeyEntry() => t.keysTitle,
    IdentityEntry() => t.identitiesTitle,
    SnippetEntry() || SnippetFolderEntry() => t.snippetsTitle,
    PortForwardEntry() => t.forwardsTitle,
    DatabaseEntry() => t.databasesTitle,
    ProxyEntry() => t.backupProxies,
    WorkspaceEntry() => t.workspacesTitle,
    KnownHostEntry() => t.knownHostsTitle,
    CloudLinkEntry() => t.cloudTitle,
    FavoriteFolderEntry() => t.backupFavoriteFolders,
    _ => t.settingsTitle,
  };
}
