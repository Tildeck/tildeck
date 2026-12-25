import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../files/document_store.dart' show DocumentStore;
import '../files/files_platform.dart';
import '../files/sftp_store.dart';
import '../files/file_store.dart' show randomHex;
import '../files/transfers.dart';
import '../l10n/app_localizations.dart';
import '../platform/clipboard_files.dart';
import '../ssh/file_browser.dart';
import '../ssh/shell_quote.dart';
import '../ssh/ssh_connector.dart' show ConnectionTarget;
import '../ssh/terminal_session.dart';
import '../vault/when_unlocked.dart';
import 'drop_files.dart';
import 'file_texts.dart';
import 'paste_dialog.dart';

class Attachments {
  Attachments(this._page, {required this.filesOf, this.platform = const FilesPlatform()});

  final State _page;
  final FileBrowser Function(TerminalSession session) filesOf;
  final FilesPlatform platform;
  final _sent = Expando<Set<Transfer>>();

  static const _ownerOnly = 0x1c0;
  static final _controlsButTabsAndLines = RegExp(r'[^\P{Cc}\t\r\n]', unicode: true);

  BuildContext get _context => _page.context;
  AppLocalizations get _t => AppLocalizations.of(_context);

  bool belongsTo(TerminalSession session, Transfer transfer) => _sent[session]?.contains(transfer) ?? false;

  Future<void> choose(TerminalSession session) async {
    try {
      final chosen = await platform.filesToUpload();
      if (chosen != null) await _send(session, chosen);
    } catch (e) {
      _sayProblem(e);
    }
  }

  Future<void> drop(TerminalSession session, List<String> paths) async {
    if (paths.isEmpty || session.state != SessionState.connected) return;
    if (session.target.localShell case final shell?) return session.pasteHere(droppedPathsInput(paths, shell.kind));
    if (!_takesFiles(session)) return;
    try {
      await _send(session, await localChoice(paths));
    } catch (e) {
      _sayProblem(e);
    }
  }

  Future<bool> paste(TerminalSession session) async {
    try {
      final copied = await clipboardFiles();
      if (copied == null) return false;
      final (:files, :pictures) = copied;
      if (session.target.localShell case final shell?) {
        if (pictures) return false;
        session.pasteHere(droppedPathsInput([for (final entry in files.entries) entry.path], shell.kind));
      } else if (_takesFiles(session)) {
        unawaited(_send(session, files, private: pictures));
      }
    } catch (e) {
      _sayProblem(e);
    }
    return true;
  }

  Future<List<Shared>> fromOtherApps() async {
    try {
      final all = [for (final shared in await DocumentStore.takeShared()) _usable(shared)];
      if (all.contains(null)) _sayProblem(const FileProblemException(FileProblem.localDenied));
      return all.nonNulls.toList();
    } catch (e) {
      _sayProblem(e);
      return const [];
    }
  }

  static Shared? _usable(Shared? shared) {
    if (shared == null) return null;
    final text = shared.text?.replaceAll(_controlsButTabsAndLines, '').trimRight() ?? '';
    return shared.files.entries.isEmpty && text.isEmpty ? null : (files: shared.files, text: text);
  }

  Future<bool> give(TerminalSession session, Shared shared) async {
    if (shared.files.entries.isNotEmpty) {
      unawaited(_send(session, shared.files));
      return true;
    }
    final text = shared.text!;
    if (linesOf(text).length > 1 && !await confirmLines(_context, text, runs: session.runsPastedLines)) return false;
    session.pasteHere(text);
    return true;
  }

  bool _takesFiles(TerminalSession session) {
    if (!session.isSsh) _say(_t.terminalTakesNoFiles);
    return session.isSsh;
  }

  Future<void> _send(TerminalSession session, Chosen chosen, {bool private = false}) async {
    if (chosen.entries.isEmpty) return;
    final opened = session.target;
    final browser = filesOf(session);
    final store = browser.store;
    try {
      final started = TransferCenter.instance.copy(
        chosen.entries,
        from: chosen.store,
        to: store,
        folder: await (private ? _privateFolder(store) : _folderOf(session, store)),
        toLabel: session.target.label,
      );
      (_sent[session] ??= {}).addAll(started);
      final ended = await Future.wait([for (final transfer in started) transfer.finished]);
      unawaited(
        _type(session, opened, [
          for (final transfer in ended)
            if (transfer.state == TransferState.done) ?transfer.result,
        ]),
      );
    } catch (e) {
      _sayProblem(e);
    } finally {
      browser.dispose();
    }
  }

  static Future<String> _folderOf(TerminalSession session, SftpStore store) async {
    final folder = session.reportedFolder;
    if (folder == null) return store.home();
    try {
      if ((await store.info(folder))?.isDirectory ?? false) return folder;
    } on FileProblemException catch (e) {
      if (e.problem == FileProblem.disconnected) rethrow;
    }
    return store.home();
  }

  static Future<String> _privateFolder(SftpStore store) async {
    final folder = '/tmp/tildeck-${randomHex(12)}';
    try {
      await store.createFolder(folder, permissions: _ownerOnly);
      await store.setFolderPermissions(folder, _ownerOnly);
      return folder;
    } on FileProblemException catch (e) {
      if (e.problem == FileProblem.disconnected) rethrow;
      return store.home();
    }
  }

  Future<void> _type(TerminalSession session, ConnectionTarget opened, List<String> paths) async {
    if (paths.isEmpty) return;
    final words = [
      for (final path in paths) isRemoteWindowsPath(path) ? quoteForRemoteWindows(path) : quoteForShell(path),
    ].join(' ');
    if (session.takesPaste && session.target.reachesSameServer(opened)) return session.pasteHere('$words ');
    await session.vault?.whenUnlocked();
    if (!_page.mounted) return;
    _say(
      _t.uploadedTo(paths.length == 1 ? paths.single : parentOf(paths.first)),
      action: SnackBarAction(
        label: _t.copyPath,
        onPressed: () => Clipboard.setData(ClipboardData(text: words)),
      ),
    );
  }

  void _sayProblem(Object error) {
    if (!_page.mounted) return;
    final problem = problemOf(error);
    _say(fileProblemText(_t, problem == FileProblem.folderAccessLost ? FileProblem.localDenied : problem));
  }

  void _say(String message, {SnackBarAction? action}) => ScaffoldMessenger.of(_context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message), persist: false, action: action));
}
