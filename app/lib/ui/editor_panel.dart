import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'desktop_sidebar.dart' show isDesktopLayout;
import 'draft_editing.dart';

typedef EditorBuilder = Widget Function({VoidCallback? onDone, EditorGuard? guard});

Future<void> showEditor(BuildContext context, EditorBuilder editor) {
  if (!isDesktopLayout(context)) {
    return Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => editor()));
  }
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => Dialog(
      clipBehavior: Clip.antiAlias,
      child: SizedBox(width: 520, height: 720, child: editor(onDone: () => closeRouteOf(context))),
    ),
  );
}

String newEntryId<E extends VaultEntry>(Vault vault) =>
    vault.unfinished<E>().where((kept) => vault.entry<E>(kept.draft.id) == null).firstOrNull?.draft.id ?? vault.newId();

class _OpenEditor {
  _OpenEditor(this.id, this.build, this.vault);

  final String id;
  final Vault? vault;
  final EditorBuilder build;
  final closed = Completer<void>();

  bool get hasNoVault => switch (vault) {
    final SharedVault shared => shared.status != VaultStatus.unlocked,
    _ => false,
  };
}

mixin EditorPanel<W extends StatefulWidget> on State<W> {
  final editorGuard = EditorGuard();
  _OpenEditor? _editor;

  bool get editsInPanel => isDesktopLayout(context);
  String? get idInPanel => _editor?.id;

  Future<void> openEditor(String id, EditorBuilder editor, {Vault? vault}) async {
    if (!editsInPanel) {
      await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => editor()));
      return;
    }
    if (!await editorGuard.mayLeave() || !mounted) return;
    final opened = _OpenEditor(id, editor, vault);
    _replaceEditor(opened);
    await opened.closed.future;
  }

  void showEditorFirst(String id, EditorBuilder editor, {Vault? vault}) => _editor = _OpenEditor(id, editor, vault);

  void reopenUnfinished<E extends VaultEntry>(PersonalVault personal, void Function(Vault vault, String id) reopen) {
    for (final vault in personal.allVaults) {
      final id = vault.unfinished<E>().firstOrNull?.draft.id;
      if (id == null || !vault.takesChanges) continue;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) reopen(vault, id);
      });
      return;
    }
  }

  Future<bool> leaveEditor() async {
    if (!await editorGuard.mayLeave() || !mounted) return false;
    _replaceEditor(null);
    return true;
  }

  void _replaceEditor(_OpenEditor? next) {
    final before = _editor;
    setState(() => _editor = next);
    before?.closed.complete();
  }

  @override
  void dispose() {
    _editor?.closed.complete();
    super.dispose();
  }

  static const _panelWidth = 460.0;
  static const _narrowestList = 400.0;

  Widget besideEditor(Widget list, {bool closed = false}) => LayoutBuilder(
    builder: (context, box) {
      final editor = closed || (_editor?.hasNoVault ?? false) ? null : _editor;
      final both = box.maxWidth >= _panelWidth + _narrowestList;
      final listWidth = editor != null && both ? box.maxWidth - _panelWidth : box.maxWidth;
      return Stack(
        children: [
          PositionedDirectional(
            top: 0,
            bottom: 0,
            start: 0,
            width: listWidth,
            child: Visibility(visible: editor == null || both, maintainState: true, child: list),
          ),
          if (editor != null)
            PositionedDirectional(
              top: 0,
              bottom: 0,
              end: 0,
              child: _PanelEntrance(
                child: Container(
                  key: const ValueKey('editorPanel'),
                  width: both ? _panelWidth : box.maxWidth,
                  decoration: BoxDecoration(
                    border: BorderDirectional(start: BorderSide(color: context.colors.line)),
                  ),
                  child: KeyedSubtree(
                    key: ObjectKey(editor),
                    child: editor.build(onDone: () => _replaceEditor(null), guard: editorGuard),
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );
}

class _PanelEntrance extends StatelessWidget {
  const _PanelEntrance({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: 1),
    duration: const Duration(milliseconds: 180),
    curve: Curves.easeOutCubic,
    child: child,
    builder: (context, v, child) => ClipRect(
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        widthFactor: v,
        child: Opacity(opacity: v, child: child),
      ),
    ),
  );
}

class EditorScaffold extends StatelessWidget {
  const EditorScaffold({
    super.key,
    required this.title,
    required this.form,
    required this.onClose,
    required this.footer,
    required this.children,
  });

  final String title;
  final Key form;
  final VoidCallback? onClose;
  final Widget footer;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(title),
      automaticallyImplyLeading: onClose == null,
      actions: [
        if (onClose != null)
          IconButton(
            key: const ValueKey('closePanel'),
            tooltip: AppLocalizations.of(context).close,
            icon: const Icon(Icons.close_rounded),
            onPressed: onClose,
          ),
      ],
    ),
    body: Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Form(
          key: form,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
          ),
        ),
      ),
    ),
    bottomNavigationBar: footer,
  );
}
