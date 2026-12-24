import 'dart:async';
import 'dart:convert';
import 'dart:io' show FileSystemException;

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'form_section.dart';

class EditorGuard {
  Future<bool> Function()? _leave;

  Future<bool> mayLeave() async => await _leave?.call() ?? true;
}

enum _Leaving { save, discard, stay }

typedef _Edit = ({Object? before, Object? written});

mixin DraftEditing<W extends StatefulWidget, E extends VaultEntry> on State<W> {
  Vault get vault;
  String get entryId;
  E get draft;
  bool get draftIsValid;
  String get draftName;
  VoidCallback? get onPanelDone;
  EditorGuard? get guard;
  void fillFrom(E? entry);
  void keepUnfinished(E draft) {}
  void showInvalidFields();

  Map<String, Object?> _stored = const {};
  E? _opened;
  Timer? _saveSoon;
  final _edits = <String, _Edit>{};
  Future<bool>? _writing;
  bool _savedSinceOpened = false;
  bool _saveFailed = false;
  bool _left = false;

  static const _typingPause = Duration(milliseconds: 500);

  bool get savesWhileTyping => onPanelDone != null;
  bool get canUndo => _edits.isNotEmpty;
  bool get saveFailed => _saveFailed;
  bool get hasUnsavedChanges => _changes.isNotEmpty;

  Map<String, Object?> get _changes => {
    for (final MapEntry(:key, :value) in draft.dataJson().entries)
      if (!_same(value, _stored[key])) key: value,
  };

  static bool _same(Object? a, Object? b) => jsonEncode(a) == jsonEncode(b);

  void startEditing() {
    _opened = vault.entry<E>(entryId);
    _stored = draft.dataJson();
    vault.beforeClosing.add(_saveBeforeClosing);
    vault.addListener(_closeWhenDeleted);
    guard?._leave = mayLeave;
  }

  void draftChanged() {
    if (!mounted || _left) return;
    setState(() {});
    if (!savesWhileTyping) return;
    _saveSoon?.cancel();
    if (hasUnsavedChanges && draftIsValid) _saveSoon = Timer(_typingPause, saveDraft);
  }

  void change(VoidCallback edit) {
    setState(edit);
    draftChanged();
  }

  Future<bool> saveDraft() async {
    _saveSoon?.cancel();
    final changes = _changes;
    if (changes.isEmpty || vault.status != VaultStatus.unlocked) return true;
    final typed = draft.dataJson();
    _rememberForUndo(changes);
    if (!await reachesDisk(vault.put(_withLatest(changes)))) return false;
    _stored = typed;
    if (mounted) setState(() => _savedSinceOpened = true);
    return true;
  }

  Future<bool> reachesDisk(Future<void> writing) => _writing = () async {
    var failed = false;
    try {
      await writing;
    } on FileSystemException {
      failed = true;
    }
    if (mounted) setState(() => _saveFailed = failed);
    return !failed;
  }();

  void _rememberForUndo(Map<String, Object?> changes) {
    final latest = vault.entry<E>(entryId)?.dataJson();
    for (final MapEntry(:key, value: written) in changes.entries) {
      final earlier = _edits[key];
      final stillOurs = earlier != null && _same(latest?[key], earlier.written);
      _edits[key] = (before: stillOurs ? earlier.before : latest?[key], written: written);
    }
  }

  VaultEntry _withLatest(Map<String, Object?> changes) => switch (vault.entry<E>(entryId)) {
    null => draft,
    final latest => VaultEntry.fromJson(entryId, draft.type, {...latest.dataJson(), ...changes}),
  };

  bool get _wasDeleted =>
      (_opened != null || _edits.isNotEmpty) && vault.status == VaultStatus.unlocked && vault.entry<E>(entryId) == null;

  void _closeWhenDeleted() {
    if (savesWhileTyping && _wasDeleted) _close();
  }

  Future<void> undoChanges() async {
    _saveSoon?.cancel();
    final undone = _putBack({
      for (final MapEntry(:key, :value) in _edits.entries) key: value.before,
    }, isNew: _opened == null);
    _edits.clear();
    _savedSinceOpened = false;
    fillFrom(vault.entry<E>(entryId));
    final shown = draft.dataJson();
    if (await reachesDisk(undone)) _stored = shown;
  }

  Future<void> _putBack(Map<String, Object?> values, {required bool isNew}) {
    if (isNew) return vault.delete(entryId);
    final latest = vault.entry<E>(entryId)?.dataJson() ?? const {};
    return vault.put(
      _withLatest({
        for (final MapEntry(:key, :value) in values.entries)
          if (_same(latest[key], _edits[key]?.written)) key: value,
      }),
    );
  }

  Future<void> saveAndClose() async {
    if (!draftIsValid) {
      showInvalidFields();
      return;
    }
    if (await saveDraft()) _close();
  }

  void _close() {
    if (!mounted || _left) return;
    setState(() => _left = true);
    final done = onPanelDone;
    done == null ? Navigator.pop(context) : done();
  }

  Future<bool> mayLeave() async {
    await _writing;
    if (!mounted || !hasUnsavedChanges) return true;
    if (savesWhileTyping && draftIsValid && await saveDraft()) return true;
    if (!mounted) return true;
    switch (await _askBeforeLeaving()) {
      case _Leaving.save:
        return saveDraft();
      case _Leaving.discard:
        await _discard();
        return true;
      case _Leaving.stay || null:
        return false;
    }
  }

  Future<void> _discard() async {
    final discarded = _saveFailed
        ? _putBack({for (final key in _changes.keys) key: _stored[key]}, isNew: _opened == null && !_savedSinceOpened)
        : null;
    _stored = draft.dataJson();
    if (discarded != null) await reachesDisk(discarded);
  }

  Future<_Leaving?> _askBeforeLeaving() {
    final t = AppLocalizations.of(context);
    final valid = draftIsValid;
    return showDialog<_Leaving>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t.unsavedTitle),
        content: Text(draftName.isEmpty ? t.unsavedNewBody : t.unsavedBody(draftName)),
        actions: [
          TextButton(
            key: const ValueKey('discardDraft'),
            onPressed: () => Navigator.pop(context, _Leaving.discard),
            child: Text(t.discard),
          ),
          TextButton(
            key: const ValueKey('keepEditing'),
            onPressed: () => Navigator.pop(context, _Leaving.stay),
            child: Text(t.keepEditing),
          ),
          if (valid)
            FilledButton(
              key: const ValueKey('saveDraft'),
              onPressed: () => Navigator.pop(context, _Leaving.save),
              child: Text(t.save),
            ),
        ],
      ),
    );
  }

  void _saveBeforeClosing() {
    if (hasUnsavedChanges && draftIsValid) saveDraft().ignore();
  }

  Future<void> closePanel() async {
    if (await mayLeave()) _close();
  }

  Widget asksBeforeLeaving(Widget child) => PopScope(
    canPop: savesWhileTyping || _left || !hasUnsavedChanges,
    onPopInvokedWithResult: (popped, _) async {
      if (!popped && !_left && await mayLeave()) _close();
    },
    child: child,
  );

  Widget editorFooter({required Key saveKey, required String missing, List<Widget> leading = const []}) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final unfinished = hasUnsavedChanges && !draftIsValid;
    final status = !savesWhileTyping
        ? null
        : unfinished
        ? missing
        : _savedSinceOpened && !_saveFailed
        ? t.changesSaved
        : null;
    final footer = FormFooter(
      children: [
        if (status != null)
          Expanded(
            child: Row(
              children: [
                Icon(
                  unfinished ? Icons.edit_note_rounded : Icons.check_circle_outline_rounded,
                  size: 18,
                  color: unfinished ? c.danger : c.success,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    status,
                    key: const ValueKey('draftStatus'),
                    style: TextStyle(color: c.muted, fontSize: 12.5),
                  ),
                ),
              ],
            ),
          ),
        ...leading,
        if (savesWhileTyping && canUndo)
          TextButton(key: const ValueKey('undoChanges'), onPressed: undoChanges, child: Text(t.undo)),
        FilledButton.icon(
          key: saveKey,
          onPressed: saveAndClose,
          icon: const Icon(Icons.check_rounded, size: 18),
          label: Text(savesWhileTyping ? t.done : t.save),
        ),
      ],
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [if (_saveFailed) saveFailure(), footer],
    );
  }

  Widget saveFailure() {
    final c = context.colors;
    return Container(
      key: const ValueKey('saveFailure'),
      color: Color.alphaBlend(c.danger.withValues(alpha: 0.1), c.surface),
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline_rounded, size: 18, color: c.danger),
          const SizedBox(width: 10),
          Expanded(child: Text(AppLocalizations.of(context).vaultNotCreated, style: const TextStyle(height: 1.4))),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _saveSoon?.cancel();
    vault.beforeClosing.remove(_saveBeforeClosing);
    vault.removeListener(_closeWhenDeleted);
    if (guard?._leave == mayLeave) guard?._leave = null;
    if (savesWhileTyping && !_left && !_wasDeleted && hasUnsavedChanges && vault.status == VaultStatus.unlocked) {
      if (draftIsValid) {
        final entry = _withLatest(_changes);
        scheduleMicrotask(() => vault.put(entry).ignore());
      } else {
        keepUnfinished(draft);
      }
    }
    super.dispose();
  }
}
