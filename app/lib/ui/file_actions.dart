import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../files/copied_files.dart';
import '../files/files_platform.dart';
import '../files/opened_copy.dart';
import '../files/transfers.dart';
import '../l10n/app_localizations.dart';
import '../settings/device_settings.dart';
import '../ssh/file_browser.dart';
import '../ssh/shell_quote.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/when_unlocked.dart';
import 'desktop_sidebar.dart' show isDesktopLayout;
import 'file_dialogs.dart';
import 'file_editor_page.dart';
import 'file_preview.dart';
import 'file_texts.dart';
import 'open_editors.dart';
import 'server_picker.dart';

typedef FileAction = ({String id, String label, IconData icon, FutureOr<void> Function() run});

class FileActions {
  FileActions(
    this._page, {
    required this.settings,
    required this.platform,
    required this.center,
    required this.editors,
    this.places,
  });

  final State _page;
  final DeviceSettingsStore settings;
  final FilesPlatform platform;
  final TransferCenter center;
  final ServerPlaces? places;
  final OpenEditors editors;

  BuildContext get _context => _page.context;
  bool get _mounted => _page.mounted;
  AppLocalizations get _t => AppLocalizations.of(_context);

  void say(String message, {SnackBarAction? action}) {
    if (!_mounted) return;
    ScaffoldMessenger.of(_context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message), persist: false, action: action));
  }

  void _sayProblem(Object error) => say(fileProblemText(_t, problemOf(error)));

  void showHidden(FolderBrowser browser) {
    browser.setShowHidden(!browser.showHidden);
    _keepView((kept) => kept.copyWith(showHidden: browser.showHidden));
  }

  void sortBy(FolderBrowser browser, SortBy by) {
    browser.setSortBy(by);
    _keepView((kept) => kept.copyWith(sortBy: browser.sortBy, reversed: browser.reversed));
  }

  void _keepView(FolderView Function(FolderView kept) change) =>
      settings.update(settings.value.copyWith(filesView: change(settings.value.filesView))).ignore();

  Future<void> newFolder(FolderBrowser browser) async {
    final t = _t;
    final name = await askForName(_context, title: t.newFolder, label: t.folderNameLabel, action: t.create);
    if (name != null) await browser.createFolder(name);
  }

  Future<void> goTo(FolderBrowser browser) async {
    final t = _t;
    final target = await askForName(
      _context,
      title: t.goToFolder,
      label: t.folderPathLabel,
      action: t.open,
      initial: browser.path,
      isPath: true,
    );
    if (target != null) await browser.goTo(target);
  }

  Future<void> rename(FolderBrowser browser, RemoteEntry entry) async {
    final t = _t;
    final name = await askForName(
      _context,
      title: t.renameTitle,
      label: t.newNameLabel,
      action: t.renameAction,
      initial: entry.name,
    );
    if (name != null && name != entry.name) await browser.rename(entry, name);
  }

  Future<void> delete(FolderBrowser browser, List<RemoteEntry> entries) async {
    if (entries.isEmpty || !await confirmDelete(_context, entries, local: browser.store.isLocal)) return;
    await browser.deleteAll(entries);
    if (browser.problem == null && entries.length == 1 && _mounted) say(_t.entryDeleted(entries.single.name));
  }

  Future<void> permissions(FileBrowser browser, RemoteEntry entry) async {
    final mode = await showDialog<int>(
      context: _context,
      builder: (_) => PermissionsDialog(entry: entry),
    );
    if (mode != null) await browser.setPermissions(entry, mode);
  }

  Future<void> copyPaths(List<RemoteEntry> entries) async {
    await Clipboard.setData(ClipboardData(text: entries.map((e) => e.path).join('\n')));
    if (_mounted) say(_t.pathCopied);
  }

  void copy(FilesSide from, List<RemoteEntry> entries, FilesSide to, {String? folder}) {
    final into = folder ?? to.browser.path;
    if (into == null || entries.isEmpty) return;
    center.copy(
      entries,
      from: from.browser.store,
      to: to.browser.store,
      folder: into,
      fromLabel: from.shownTitle,
      toLabel: to.shownTitle,
    );
  }

  void remember(FilesSide side, List<RemoteEntry> entries) {
    if (entries.isEmpty) return;
    center.copied.value = CopiedFiles(side, entries);
    say(_t.filesCopied(entries.length));
  }

  CopiedFiles? get copied => switch (center.copied.value) {
    final copied? when copied.stillOpen => copied,
    _ => null,
  };

  void paste(FilesSide to) {
    final from = copied;
    if (from != null) return copy(from.from, from.entries, to);
    center.copied.value = null;
    say(_t.copiedFilesClosed);
  }

  Future<void> uploadPaths(List<String> paths, FilesSide to, {String? folder}) async {
    final into = folder ?? to.browser.path;
    if (into == null || paths.isEmpty) return;
    final chosen = await localChoice(paths);
    center.copy(chosen.entries, from: chosen.store, to: to.browser.store, folder: into, toLabel: to.shownTitle);
  }

  Future<void> upload(FilesSide to, {bool folder = false}) async {
    final into = to.browser.path;
    if (into == null) return;
    final store = to.browser.store..hold();
    try {
      final chosen = await (folder ? platform.folderToUpload() : platform.filesToUpload());
      if (chosen != null) {
        center.copy(chosen.entries, from: chosen.store, to: store, folder: into, toLabel: to.shownTitle);
      }
    } catch (e) {
      _sayProblem(e);
    } finally {
      store.release();
    }
  }

  Future<void> download(FilesSide from, List<RemoteEntry> entries, {bool choose = false}) async {
    if (entries.isEmpty) return;
    final store = from.browser.store..hold();
    try {
      final place = await platform.downloadPlace(settings, choose: choose);
      if (place == null) return;
      final started = center.copy(
        entries,
        from: store,
        to: place.store,
        folder: place.folder,
        fromLabel: from.shownTitle,
        toLabel: place.label,
      );
      unawaited(_tellWhenDone(started));
    } catch (e) {
      _sayProblem(e);
    } finally {
      store.release();
    }
  }

  Future<void> _tellWhenDone(List<Transfer> started) async {
    final ended = await Future.wait([for (final transfer in started) transfer.finished]);
    final done = [
      for (final transfer in ended)
        if (transfer.state == TransferState.done) transfer,
    ];
    if (done.isEmpty || !_mounted) return;
    final t = _t;
    if (done.length > 1) return say(t.filesSavedTo(done.length, done.first.toLabel));
    final one = done.single;
    Future<void> use(Future<bool> Function() action) async {
      if (await problemWithResult(t, one, action) case final problem? when _mounted) say(problem);
    }

    say(
      t.fileSaved(platform.isAndroid ? '${one.toLabel}${one.result}' : one.result!),
      action: one.entry.isDirectory
          ? platform.hasLocalFiles
                ? SnackBarAction(label: t.showInFolder, onPressed: () => use(() => platform.showLocal(one.result!)))
                : null
          : isRunnable(one.name)
          ? null
          : SnackBarAction(label: t.open, onPressed: () => use(() => platform.openResult(one))),
    );
  }

  Future<void> copyToServer(FilesSide from, List<RemoteEntry> entries) async {
    final t = _t;
    final to = await places?.pick(_context, title: t.copyToServerTitle);
    if (to == null) return;
    if (!_page.mounted) return to.browser.dispose();
    to.browser.view = settings.value.filesView;
    try {
      final folder = await Navigator.of(_page.context).push<String>(
        MaterialPageRoute(
          builder: (_) => FolderChooser(side: to, actions: this),
        ),
      );
      if (folder == null || entries.isEmpty) return;
      copy(from, entries, to, folder: folder);
      if (_mounted) say(t.copyingTo(to.shownTitle));
    } finally {
      to.browser.dispose();
    }
  }

  Future<void> open(FilesSide side, RemoteEntry entry) async {
    final browser = side.browser;
    if (entry.isDirectory) return browser.open(entry.path);
    if (entry.isSpecial) return say(fileProblemText(_t, FileProblem.notRegular));
    if (browser is! FileBrowser) {
      if (!await platform.openLocal(entry.path) && _mounted) say(_t.noProgramOpens(entry.name));
      return;
    }
    final program = platform.opensPrograms ? _programFor(entry) : null;
    if (program != null) return openInProgram(browser, entry, program: program);
    if (isImage(entry.name)) return _preview(side, entry);
    if (editors.showKnown(browser, entry.path)) return;
    if (!isSurelyNotText(entry.name)) {
      final file = await browser.openText(entry);
      if (file != null) return _editor(browser, file);
      if (browser.problem != FileProblem.notText && browser.problem != FileProblem.tooLarge) return;
      browser.clearProblem();
    }
    if (_mounted) await _offerElsewhere(side, entry);
  }

  String? _programFor(RemoteEntry entry) {
    final DeviceSettings(:openWith, :textEditor) = settings.value;
    return openWith[fileKindOf(entry.name)] ?? (isImage(entry.name) || isSurelyNotText(entry.name) ? null : textEditor);
  }

  Future<void> edit(FileBrowser browser, RemoteEntry entry) async {
    if (editors.showKnown(browser, entry.path)) return;
    final file = await browser.openText(entry);
    if (file != null) await _editor(browser, file);
  }

  Future<void> editInTerminal(FileBrowser browser, RemoteEntry entry) async {
    final target = await browser.terminalTarget!();
    if (target != null && _mounted) {
      places!.runInTerminal!(target, editorCommand(settings.value.terminalEditor, entry.path));
    }
  }

  Future<void> _editor(FileBrowser browser, EditedFile file) async {
    if (!_mounted) return;
    if (isDesktopLayout(_context)) return editors.open(browser, file);
    await Navigator.of(_context).push(
      MaterialPageRoute<void>(
        builder: (_) => FileEditorPage(browser: browser, file: file),
      ),
    );
    final vault = places?.vault;
    if (file.unsaved == null || vault == null) return;
    await vault.whenUnlocked();
    await WidgetsBinding.instance.endOfFrame;
    if (file.unsaved != file.text) return _editor(browser, file);
    file.unsaved = null;
    browser.editing.remove(file);
  }

  Future<void> _preview(FilesSide side, RemoteEntry entry) async {
    final browser = side.browser as FileBrowser;
    final bytes = await browser.preview(entry);
    if (bytes == null || !_page.mounted) return;
    await showImagePreview(_page.context, entry: entry, bytes: bytes, onDownload: () => download(side, [entry]));
  }

  Future<void> _offerElsewhere(FilesSide side, RemoteEntry entry) async {
    final t = _t;
    final programs = platform.opensPrograms && !isRunnable(entry.name);
    final choice = await showDialog<String>(
      context: _context,
      builder: (context) => AlertDialog(
        title: Text(t.cannotShowTitle),
        content: Text(programs ? t.cannotShowOpen(entry.name) : t.cannotShowDownload(entry.name)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
          if (programs)
            OutlinedButton(
              key: const ValueKey('downloadInstead'),
              onPressed: () => Navigator.pop(context, 'download'),
              child: Text(t.download),
            ),
          FilledButton(
            key: ValueKey(programs ? 'openInProgram' : 'downloadInstead'),
            autofocus: true,
            onPressed: () => Navigator.pop(context, programs ? 'open' : 'download'),
            child: Text(programs ? t.openDefaultProgram : t.download),
          ),
        ],
      ),
    );
    if (choice == 'download') await download(side, [entry]);
    if (choice == 'open') await openInProgram(side.browser as FileBrowser, entry);
  }

  Future<void> openInProgram(FileBrowser browser, RemoteEntry entry, {String? program}) async {
    final t = _t;
    try {
      final known = browser.opened.where((copy) => copy.version.path == entry.path).firstOrNull;
      if (known?.state == CopyState.opening) return;
      final copy = known ?? await OpenedCopy.open(browser, entry, await platform.temporary());
      if (copy == null) return;
      if (browser.disposed) return copy.close();
      copy.watch();
      browser.openedChanged();
      if (await platform.openLocal(copy.file.path, program: program)) return;
      await copy.close();
      browser.openedChanged();
      say(t.noProgramOpens(entry.name));
    } catch (e) {
      _sayProblem(e);
    }
  }

  Future<void> openWith(FileBrowser browser, RemoteEntry entry) async {
    final DeviceSettings(openWith: known, :textEditor) = settings.value;
    final used = {...known.values, ?textEditor};
    final chosen = used.isEmpty ? anotherProgram : await chooseUsedProgram(_context, entry.name, used);
    final program = chosen == anotherProgram ? await platform.chooseProgram() : chosen;
    if (program == null) return;
    final now = settings.value;
    await settings.update(now.copyWith(openWith: {...now.openWith, fileKindOf(entry.name): program}));
    if (_mounted) await openInProgram(browser, entry, program: program);
  }

  FavoriteFolderEntry? favorite(FilesSide side) =>
      places?.vault.favoriteFolders(side.shownTitle).where((folder) => folder.path == side.browser.path).firstOrNull;

  Future<void> toggleFavorite(FilesSide side) async {
    final vault = places!.vault;
    final known = favorite(side);
    if (known != null) return vault.delete(known.id);
    await vault.put(FavoriteFolderEntry(id: vault.newId(), server: side.shownTitle, path: side.browser.path!));
  }

  List<FileAction?> about(FilesSide side, List<RemoteEntry> entries, {FilesSide? other}) {
    final t = _t;
    final browser = side.browser;
    final server = browser is FileBrowser ? browser : null;
    final one = entries.length == 1 ? entries.single : null;
    final file = one != null && !one.isDirectory && !one.isSpecial ? one : null;
    final programs = platform.opensPrograms && file != null;
    return [
      if (one != null && !one.isSpecial)
        (id: 'open', label: t.open, icon: Icons.visibility_outlined, run: () => open(side, one)),
      if (server != null && file != null)
        (id: 'edit', label: t.editFile, icon: Icons.edit_outlined, run: () => edit(server, file)),
      if (server?.terminalTarget != null && places?.runInTerminal != null && file != null)
        (
          id: 'editTerminal',
          label: t.editInTerminal,
          icon: Icons.terminal_rounded,
          run: () => editInTerminal(server!, file),
        ),
      if (server != null && programs) ...[
        if (!isRunnable(file.name))
          (
            id: 'openDefault',
            label: t.openDefaultProgram,
            icon: Icons.open_in_new_rounded,
            run: () => openInProgram(server, file),
          ),
        (id: 'openWith', label: t.openWithProgram, icon: Icons.apps_rounded, run: () => openWith(server, file)),
      ],
      if (server == null && one != null && platform.hasLocalFiles)
        (
          id: 'show',
          label: t.showInFolder,
          icon: Icons.folder_open_rounded,
          run: () async => platform.showLocal(one.path),
        ),
      null,
      (id: 'copyFiles', label: t.copy, icon: Icons.copy_all_rounded, run: () => remember(side, entries)),
      if (other != null)
        (
          id: 'copyOver',
          label: t.copyToSide(other.shownTitle.isEmpty ? t.thisComputer : other.shownTitle),
          icon: Icons.swap_horiz_rounded,
          run: () => copy(side, entries, other),
        ),
      if (server != null) ...[
        (id: 'download', label: t.download, icon: Icons.download_rounded, run: () => download(side, entries)),
        (
          id: 'downloadTo',
          label: t.downloadTo,
          icon: Icons.drive_file_move_outline,
          run: () => download(side, entries, choose: true),
        ),
        if (places != null)
          (id: 'copyServer', label: t.copyToServer, icon: Icons.dns_outlined, run: () => copyToServer(side, entries)),
      ],
      null,
      if (one != null)
        (
          id: 'rename',
          label: t.renameAction,
          icon: Icons.drive_file_rename_outline_rounded,
          run: () => rename(browser, one),
        ),
      if (server != null && one != null)
        (
          id: 'permissions',
          label: t.permissionsTitle,
          icon: Icons.lock_open_rounded,
          run: () => permissions(server, one),
        ),
      (id: 'copyPath', label: t.copyPath, icon: Icons.content_copy_rounded, run: () => copyPaths(entries)),
      (id: 'delete', label: t.deleteAction, icon: Icons.delete_outline_rounded, run: () => delete(browser, entries)),
    ];
  }
}

List<PopupMenuEntry<FileAction>> actionItems(BuildContext context, List<FileAction?> actions) => [
  for (final action in actions)
    if (action == null)
      const PopupMenuDivider()
    else
      PopupMenuItem(
        key: ValueKey('action-${action.id}'),
        value: action,
        height: 40,
        child: Row(
          children: [
            Icon(action.icon, size: 18, color: context.colors.muted),
            const SizedBox(width: 12),
            Flexible(child: Text(action.label)),
          ],
        ),
      ),
];
