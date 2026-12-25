import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/file_browser.dart';
import '../theme.dart';
import 'file_dialogs.dart';
import 'file_editor_page.dart';
import 'file_texts.dart';
import 'tab_strip.dart' show revealInStrip;

class OpenEditor {
  OpenEditor(this.browser, this.file);

  final FileBrowser browser;
  final EditedFile file;
  final page = GlobalKey<FileEditorPageState>();
  final tab = GlobalKey();

  bool get unsaved => browser.editing.contains(file);
}

class OpenEditors extends ChangeNotifier {
  final editors = <OpenEditor>[];
  OpenEditor? _shown;
  OpenEditor? get shown => _shown;

  void show(OpenEditor? editor) {
    _shown = editor;
    notifyListeners();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      editor?.page.currentState?.takeKeyboard();
      if (editor?.tab.currentContext case final tab? when tab.mounted) revealInStrip(tab);
    });
  }

  bool showKnown(FileBrowser browser, String path) {
    final known = editors.where((editor) => editor.browser == browser && editor.file.path == path).firstOrNull;
    if (known != null) show(known);
    return known != null;
  }

  void open(FileBrowser browser, EditedFile file) {
    if (browser.disposed || showKnown(browser, file.path)) return;
    final editor = OpenEditor(browser, file);
    editors.add(editor);
    show(editor);
  }

  Future<bool> close(BuildContext context, Iterable<OpenEditor> closing) async {
    final gone = closing.toList();
    final unsaved = {
      for (final editor in gone)
        if (editor.unsaved) editor.file.name,
    };
    if (unsaved.isNotEmpty && !await confirmDiscard(context, unsaved.join(', '))) return false;
    for (final editor in gone) {
      final at = editors.indexOf(editor);
      if (at < 0) continue;
      editors.removeAt(at);
      editor.browser.editing.remove(editor.file);
      if (_shown == editor) _shown = editors.isEmpty ? null : editors[at == 0 ? 0 : at - 1];
    }
    show(_shown);
    return true;
  }

  Future<bool> closeOf(BuildContext context, FolderBrowser browser) =>
      close(context, editors.where((editor) => editor.browser == browser));
}

class EditorsOverFiles extends StatelessWidget {
  const EditorsOverFiles({
    super.key,
    required this.editors,
    required this.titleOf,
    required this.onFiles,
    required this.files,
  });

  final OpenEditors editors;
  final String Function(FileBrowser browser) titleOf;
  final VoidCallback onFiles;
  final Widget files;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: editors,
    builder: (context, _) {
      final shown = editors.shown;
      final visible = Visibility.of(context);
      return PopScope(
        canPop: shown == null || !visible,
        onPopInvokedWithResult: (popped, _) {
          if (!popped && visible) onFiles();
        },
        child: Column(
          children: [
            if (editors.editors.isNotEmpty)
              ListenableBuilder(
                listenable: Listenable.merge([for (final editor in editors.editors) editor.browser]),
                builder: (context, _) => SizedBox(width: double.infinity, height: 40, child: _strip(context)),
              ),
            Expanded(
              key: const ValueKey('filesOrEditor'),
              child: IndexedStack(
                sizing: StackFit.expand,
                index: shown == null ? 0 : editors.editors.indexOf(shown) + 1,
                children: [
                  ExcludeFocus(key: const ValueKey('filesUnderEditors'), excluding: shown != null, child: files),
                  for (final editor in editors.editors)
                    ExcludeFocus(
                      key: ObjectKey(editor),
                      excluding: editor != shown,
                      child: FileEditorPage(
                        key: editor.page,
                        browser: editor.browser,
                        file: editor.file,
                        inStrip: true,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );

  Widget _strip(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return Material(
      key: const ValueKey('editorStrip'),
      color: c.page,
      shape: Border(bottom: BorderSide(color: c.line)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Row(
          children: [
            _StripItem(
              key: const ValueKey('editorStripFiles'),
              icon: Icons.folder_outlined,
              label: t.filesTitle,
              on: editors.shown == null,
              onTap: onFiles,
            ),
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final editor in editors.editors)
                      Tooltip(
                        key: editor.tab,
                        message: ltr('${titleOf(editor.browser)}:${editor.file.path}'),
                        waitDuration: const Duration(milliseconds: 600),
                        child: _StripItem(
                          key: ValueKey('openEditor-${editor.file.name}'),
                          icon: Icons.edit_note_rounded,
                          label: '${editor.file.name}${editor.unsaved ? ' *' : ''}',
                          isName: true,
                          on: editors.shown == editor,
                          onTap: () => editors.show(editor),
                          close: IconButton(
                            key: ValueKey('closeEditor-${editor.file.name}'),
                            tooltip: t.close,
                            iconSize: 15,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints.tightFor(width: 26, height: 26),
                            onPressed: () => editors.close(context, [editor]),
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StripItem extends StatelessWidget {
  const _StripItem({
    super.key,
    required this.icon,
    required this.label,
    required this.on,
    required this.onTap,
    this.isName = false,
    this.close,
  });

  final IconData icon;
  final String label;
  final bool on;
  final VoidCallback onTap;
  final bool isName;
  final Widget? close;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      selected: on,
      child: InkWell(
        onTap: onTap,
        child: Container(
          height: 39,
          padding: EdgeInsetsDirectional.only(start: 10, end: close == null ? 12 : 4),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: on ? c.brand : Colors.transparent, width: 2)),
          ),
          child: Row(
            children: [
              Icon(icon, size: 17, color: on ? c.brand : c.muted),
              const SizedBox(width: 7),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 220),
                child: Text(
                  label,
                  textDirection: isName ? TextDirection.ltr : null,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: on ? c.ink : c.muted, fontWeight: on ? FontWeight.w600 : FontWeight.w500),
                ),
              ),
              if (close case final close?) ...[const SizedBox(width: 4), close],
            ],
          ),
        ),
      ),
    );
  }
}
