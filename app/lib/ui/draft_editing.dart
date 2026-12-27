import 'dart:async';
import 'dart:io' show FileSystemException;

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/take_back.dart';
import '../vault/usage.dart';
import '../vault/vault.dart';
import 'form_section.dart';
import 'vault_switcher.dart';

class EditorGuard {
  Future<bool> Function()? _leave;

  Future<bool> mayLeave() async => await _leave?.call() ?? true;
}

void closeRouteOf(BuildContext context) {
  final route = ModalRoute.of(context)!;
  if (route.isCurrent) {
    Navigator.pop(context);
  } else if (route.isActive) {
    Navigator.of(context).removeRoute(route);
  }
}

enum _Leaving { save, discard, stay }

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
  void keepThroughLock(E draft) {}
  Iterable<VaultEntry> get savedAlongside => const [];
  Set<String> get filledInByTheApp => const {};
  bool get onThisDevice => false;
  set onThisDevice(bool on) {}
  bool get savedOnThisDevice => false;
  Future<void> saveForThisDevice() async {}
  void showInvalidFields();

  Map<String, Object?> _givenToVault = const {};
  Map<String, Object?> _savedAs = const {};
  E? _opened;
  Timer? _saveSoon;
  final _beforeEditing = <String, Object?>{};
  final _onDisk = <String, Object?>{};
  final _alongsideOnDisk = <String, ({VaultEntry? entry, VaultEntry replacement})>{};
  Future<bool>? _writing;
  bool _onThisDeviceBefore = false;
  bool? _onThisDeviceOnDisk;
  bool _waitsForDisk = false;
  bool _savedSinceOpened = false;
  bool _saveFailed = false;
  bool _wroteAllOfIt = false;
  bool _left = false;

  static const _noEntry = Object();

  static const _typingPause = Duration(milliseconds: 500);

  bool get savesWhileTyping => onPanelDone != null;
  bool get canUndo =>
      savedOnThisDevice != _onThisDeviceBefore ||
      _beforeEditing.isNotEmpty && (_isOnlyOurs || _stillOurs(_beforeEditing).isNotEmpty);
  bool get saveFailed => _saveFailed;
  bool get hasUnsavedChanges => _waitsForDisk || _changes.isNotEmpty || _changedOnThisDevice;
  bool get _changedOnThisDevice => onThisDevice != savedOnThisDevice;

  Map<String, Object?> get _changes => {
    for (final MapEntry(:key, :value) in draft.dataJson().entries)
      if (!sameData(value, _givenToVault[key])) key: value,
  };

  void startEditing() {
    _opened = vault.entry<E>(entryId);
    _givenToVault = draft.dataJson();
    _onThisDeviceBefore = savedOnThisDevice;
    vault.beforeClosing.add(_saveBeforeClosing);
    vault.addListener(_vaultChanged);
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
    if (!mounted) return;
    setState(edit);
    draftChanged();
  }

  Future<bool> saveDraft() async {
    _saveSoon?.cancel();
    if (_left || vault.status != VaultStatus.unlocked || !vault.takesChanges) return true;
    final changes = _changes, alongside = savedAlongside.toList();
    if (changes.isEmpty && alongside.isEmpty && !_waitsForDisk && !_changedOnThisDevice) return true;
    final latest = vault.entry<E>(entryId)?.dataJson();
    if (changes.isNotEmpty) _wroteAllOfIt = latest == null || _isOnlyOurs;
    for (final key in changes.keys) {
      final before = latest == null ? _noEntry : latest[key];
      if (!_beforeEditing.containsKey(key) || !_isStillOurs(key, latest)) _beforeEditing[key] = before;
      _onDisk.putIfAbsent(key, () => before);
    }
    for (final entry in alongside) {
      final onDisk = _alongsideOnDisk[entry.id];
      _alongsideOnDisk[entry.id] = (
        entry: onDisk == null ? vault.entry<VaultEntry>(entry.id) : onDisk.entry,
        replacement: entry,
      );
    }
    _onThisDeviceOnDisk ??= savedOnThisDevice;
    final edited = _draftOnLatest;
    final entries = [if (changes.isNotEmpty) edited, ...alongside];
    final saved = edited.dataJson();
    _savedAs = {..._savedAs, for (final key in changes.keys) key: saved[key]};
    _givenToVault = draft.dataJson();
    if (!await _reachesDisk(Future.wait([vault.putAll(entries), saveForThisDevice()]))) return false;
    if (mounted) setState(() => _savedSinceOpened = true);
    return true;
  }

  Future<bool> _reachesDisk(Future<void> writing) {
    _waitsForDisk = true;
    late final Future<bool> latest;
    return _writing = latest = () async {
      var failed = false;
      try {
        await writing;
      } on FileSystemException {
        failed = true;
      }
      if (!failed && identical(_writing, latest)) _forgetWhatIsOnDisk();
      if (mounted) setState(() => _saveFailed = failed);
      return !failed;
    }();
  }

  void _forgetWhatIsOnDisk() {
    _waitsForDisk = false;
    _onDisk.clear();
    _alongsideOnDisk.clear();
    _onThisDeviceOnDisk = null;
  }

  bool _isStillOurs(String key, Map<String, Object?>? latest) => sameData(latest?[key], _savedAs[key]);

  bool get _isOnlyOurs => switch (vault.entry<E>(entryId)) {
    final entry? when _wroteAllOfIt =>
      entry.newerFields.isEmpty && sameData(_typed(entry.dataJson()), _typed(_givenToVault)) && !_isInUse,
    _ => false,
  };

  Map<String, Object?> _typed(Map<String, Object?> data) =>
      {...data}..removeWhere((key, _) => filledInByTheApp.contains(key));

  bool get _isInUse =>
      !EntryUsers.of(vault, {entryId}).isEmpty ||
      vault.workspaces.any((workspace) => workspace.hostIds.contains(entryId)) ||
      vault.snippets.any((snippet) => snippet.targets.contains(entryId)) ||
      vault.cloudLinks.any((link) => link.groupId == entryId);

  VaultEntry _withLatest(Map<String, Object?> changes) => switch (vault.entry<E>(entryId)) {
    null => draft,
    final latest => VaultEntry.fromJson(entryId, draft.type, {...latest.dataJson(), ...changes}),
  };

  VaultEntry get _draftOnLatest => _withLatest(
    editsOnto(vault.entry<E>(entryId)?.dataJson() ?? const {}, before: _givenToVault, after: draft.dataJson()),
  );

  bool get _wasDeleted =>
      (_opened != null || _beforeEditing.isNotEmpty) &&
      vault.status == VaultStatus.unlocked &&
      vault.entry<E>(entryId) == null;

  bool get _vaultIsGone => switch (vault) {
    SharedVault(:final isDeletedFromDevice) => isDeletedFromDevice,
    _ => false,
  };

  void _vaultChanged() {
    if (_vaultIsGone) {
      if (mounted && !_left) {
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(SnackBar(content: Text(AppLocalizations.of(context).teamErrorVaultGone)));
      }
      return _close();
    }
    if (_wasDeleted || !vault.takesChanges) return _close();
    if (savesWhileTyping && mounted) setState(() {});
  }

  Future<void> undoChanges() async {
    _saveSoon?.cancel();
    final latest = vault.entry<E>(entryId)?.dataJson();
    final undone = _stillOurs(_beforeEditing);
    for (final key in undone.keys) {
      _onDisk.putIfAbsent(key, () => latest?[key]);
    }
    _onThisDeviceOnDisk ??= savedOnThisDevice;
    final writing = _isOnlyOurs ? vault.delete(entryId) : vault.putAll([if (undone.isNotEmpty) _withLatest(undone)]);
    _beforeEditing.clear();
    _savedSinceOpened = _wroteAllOfIt = false;
    _opened = vault.entry<E>(entryId);
    fillFrom(_opened);
    onThisDevice = _onThisDeviceBefore;
    _savedAs = _givenToVault = draft.dataJson();
    await _reachesDisk(Future.wait([writing, saveForThisDevice()]));
  }

  Map<String, Object?> _stillOurs(Map<String, Object?> earlier) {
    final latest = vault.entry<E>(entryId)?.dataJson();
    return {
      if (latest != null)
        for (final MapEntry(:key, :value) in earlier.entries)
          if (!identical(value, _noEntry) && _isStillOurs(key, latest)) key: value,
    };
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
    done == null ? closeRouteOf(context) : done();
  }

  Future<bool> mayLeave() async {
    await _writing;
    if (!mounted || !hasUnsavedChanges || !vault.takesChanges || _vaultIsGone) return true;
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
    final earlier = _stillOurs(_onDisk);
    final alongside = _alongsideOnDisk.values.where((e) => _holds(e.replacement)).toList();
    final neverSaved = _onDisk.containsValue(_noEntry) && _isOnlyOurs;
    _givenToVault = draft.dataJson();
    onThisDevice = _onThisDeviceOnDisk ?? savedOnThisDevice;
    if (!_waitsForDisk) return;
    _forgetWhatIsOnDisk();
    _saveFailed = false;
    try {
      await Future.wait([
        vault.putAll(
          [if (earlier.isNotEmpty && !neverSaved) _withLatest(earlier), for (final e in alongside) ?e.entry],
          deleting: [
            if (neverSaved) entryId,
            for (final e in alongside)
              if (e.entry == null) e.replacement.id,
          ],
        ),
        saveForThisDevice(),
      ]);
    } on FileSystemException {
      return;
    }
  }

  bool _holds(VaultEntry entry) => sameData(vault.entry<VaultEntry>(entry.id)?.dataJson(), entry.dataJson());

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
    if (_left || !hasUnsavedChanges || !vault.takesChanges) return;
    if (draftIsValid) return saveDraft().ignore();
    keepThroughLock(_draftOnLatest as E);
    saveForThisDevice().ignore();
  }

  Future<void> closePanel() async {
    if (await mayLeave()) _close();
  }

  Widget vaultField(ValueChanged<Vault>? onVault) => VaultField(
    vault: vault,
    onChanged: onVault == null || _opened != null || _savedSinceOpened || hasUnsavedChanges
        ? null
        : (chosen) {
            if (onPanelDone == null) _close();
            onVault(chosen);
          },
  );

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
        : _savedSinceOpened && !hasUnsavedChanges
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
    vault.removeListener(_vaultChanged);
    if (guard?._leave == mayLeave) guard?._leave = null;
    if (savesWhileTyping &&
        !_left &&
        !_wasDeleted &&
        hasUnsavedChanges &&
        vault.status == VaultStatus.unlocked &&
        vault.takesChanges) {
      if (draftIsValid) {
        final entry = _draftOnLatest;
        scheduleMicrotask(() => vault.put(entry).ignore());
      } else {
        keepUnfinished(_draftOnLatest as E);
      }
      scheduleMicrotask(() => saveForThisDevice().ignore());
    }
    super.dispose();
  }
}

mixin KeepsUnfinishedInVault<W extends StatefulWidget, E extends VaultEntry> on DraftEditing<W, E> {
  void openDraft([E? template]) {
    fillFrom(vault.entry<E>(entryId));
    startEditing();
    final kept = vault.unfinished<E>().where((kept) => kept.draft.id == entryId).firstOrNull;
    vault.forgetUnfinished(entryId);
    final prefilled = kept != null
        ? onLatest(vault, kept.draft, opened: kept.changes)
        : _opened == null
        ? template
        : null;
    if (prefilled == null) return;
    fillFrom(prefilled);
    WidgetsBinding.instance.addPostFrameCallback((_) => draftChanged());
  }

  @override
  void keepUnfinished(E draft) => vault.keepUnfinished(draft);

  @override
  void keepThroughLock(E draft) => keepUnfinished(draft);
}
