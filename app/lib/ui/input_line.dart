import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xterm/xterm.dart';

import '../l10n/app_localizations.dart';
import '../ssh/command_draft.dart';
import '../ssh/terminal_session.dart';
import '../terminal/sticky_modifiers.dart';
import '../theme.dart';
import 'paste_dialog.dart';

class InputLineControl extends ChangeNotifier implements CommandDraft {
  InputLineControl(this.session, {required this.terminalFocus, required this.isTyping, required this.earlierCommands}) {
    text.addListener(notifyListeners);
    session.addListener(_follow);
    session.terminal.addListener(_outputArrived);
  }

  final TerminalSession session;
  final FocusNode Function() terminalFocus;
  final bool Function() isTyping;
  final List<String> Function() earlierCommands;

  static const _quiet = Duration(milliseconds: 150);

  final text = TextEditingController();
  final focus = FocusNode(debugLabel: 'inputLine');

  bool _on = false;
  bool _ready = false;
  bool _awaitsOutput = false;
  Timer? _settles;
  int _recalled = 0;
  String _draft = '';

  bool get isShown => _on && session.state == SessionState.connected && !session.inFullScreen;

  @override
  bool get isReady => _ready && isShown;

  bool get hasFocus => isReady && focus.hasFocus;

  bool get takesKeys => hasFocus || (isReady && text.text.isNotEmpty);

  set on(bool value) {
    if (_on == value) return;
    _on = value;
    if (!value) text.clear();
    _follow();
  }

  void _outputArrived() {
    _awaitsOutput = false;
    _settles?.cancel();
    _settles = null;
    _follow();
  }

  void _follow() {
    if (session.atPasswordPrompt || session.commandLine.awaitsPassword || session.state != SessionState.connected) {
      _forgetText();
    }
    final atPrompt = isShown && !_awaitsOutput && session.commandLine.atShellPrompt;
    if (!atPrompt) {
      _settles?.cancel();
      _settles = null;
      final keepsText = isShown && _ready && text.text.isNotEmpty;
      if (!keepsText) _become(ready: false);
    } else if (!_ready) {
      _settles ??= Timer(_quiet, () {
        _settles = null;
        if (isShown && !_awaitsOutput && session.commandLine.atShellPrompt) _become(ready: true);
      });
    }
  }

  void _become({required bool ready}) {
    if (_ready == ready) return;
    _ready = ready;
    notifyListeners();
    takeFocus();
  }

  void takeFocus() {
    if (isReady) {
      if (terminalFocus().hasFocus && isTyping()) focus.requestFocus();
    } else if (focus.hasFocus) {
      terminalFocus().requestFocus();
    }
  }

  void _forgetText() {
    _recalled = 0;
    _draft = '';
    if (text.text.isNotEmpty) text.clear();
  }

  @override
  bool get hasSeveralLines => linesOf(text.text).length > 1;

  @override
  String? takeSingleLine() => hasSeveralLines ? null : withoutEnterAtEnd(_take());

  String _take() {
    final held = text.text;
    _forgetText();
    return held;
  }

  @override
  void replace(String command) => _hold(command, command.length);

  void _hold(String command, int caret) {
    text.value = TextEditingValue(
      text: command,
      selection: TextSelection.collapsed(offset: caret),
    );
    takeFocus();
  }

  @override
  void insert(String added) {
    final typed = added.replaceAll('\r\n', '\n');
    final selection = text.selection.isValid ? text.selection : TextSelection.collapsed(offset: text.text.length);
    _hold(text.text.replaceRange(selection.start, selection.end, typed), selection.start + typed.length);
  }

  bool get caretAtEnd => text.selection.isCollapsed && text.selection.end == text.text.length;

  bool get hasSelection => text.selection.isValid && !text.selection.isCollapsed;

  void send() {
    if (!isReady) return;
    final command = _take();
    _awaitsOutput = true;
    if (command.trim().isEmpty) {
      session.terminal.keyInput(TerminalKey.enter);
    } else {
      session.runTogether(command);
    }
    _follow();
  }

  void handToShell(TerminalKey key, {bool ctrl = false}) {
    final typed = takeSingleLine();
    if (typed == null) return;
    if (typed.isNotEmpty) session.completeInShell(typed);
    session.terminal.keyInput(key, ctrl: ctrl);
  }

  bool key(TerminalKey key, {bool shift = false, bool alt = false, bool ctrl = false}) {
    if (!takesKeys) return false;
    if (ctrl && !alt) return _controlKey(key);
    if (alt || shift) return false;
    switch (key) {
      case TerminalKey.enter || TerminalKey.numpadEnter:
        send();
      case TerminalKey.tab:
        handToShell(key);
      case TerminalKey.arrowUp:
        _recall(1);
      case TerminalKey.arrowDown:
        _recall(-1);
      case TerminalKey.arrowLeft:
        _moveTo(text.selection.start - 1);
      case TerminalKey.arrowRight:
        _moveTo(text.selection.end + 1);
      case TerminalKey.home:
        _moveTo(0);
      case TerminalKey.end:
        _moveTo(text.text.length);
      case TerminalKey.backspace:
        _erase(-1);
      case TerminalKey.delete:
        _erase(1);
      default:
        return false;
    }
    return true;
  }

  bool ctrlWith(String character) {
    final typed = charToTerminalKey(latinKeyOf(character));
    return typed != null && key(typed, ctrl: true);
  }

  bool _controlKey(TerminalKey key) {
    switch (key) {
      case TerminalKey.keyC:
        _forgetText();
        session.terminal.keyInput(key, ctrl: true);
      case TerminalKey.keyL:
        session.terminal.keyInput(key, ctrl: true);
      case TerminalKey.keyD:
        if (text.text.isEmpty) session.terminal.keyInput(key, ctrl: true);
      case TerminalKey.keyR:
        handToShell(key, ctrl: true);
      case TerminalKey.keyU:
        _forgetText();
      default:
        return false;
    }
    return true;
  }

  void _moveTo(int offset) => text.selection = TextSelection.collapsed(offset: offset.clamp(0, text.text.length));

  void _erase(int by) {
    if (hasSelection) return insert('');
    final at = text.selection.isValid ? text.selection.end : text.text.length;
    final before = text.text.substring(0, at).characters, after = text.text.substring(at).characters;
    final kept = by < 0 ? '${before.skipLast(1)}' : '$before';
    text.value = TextEditingValue(
      text: '$kept${by < 0 ? after : after.skip(1)}',
      selection: TextSelection.collapsed(offset: kept.length),
    );
  }

  void _recall(int by) {
    final commands = {...earlierCommands().reversed}.toList();
    final at = (_recalled + by).clamp(0, commands.length);
    if (at == _recalled) return;
    if (_recalled == 0) _draft = text.text;
    replace(at == 0 ? _draft : commands[at - 1]);
    _recalled = at;
  }

  @override
  void dispose() {
    _settles?.cancel();
    session.removeListener(_follow);
    session.terminal.removeListener(_outputArrived);
    text.dispose();
    focus.dispose();
    super.dispose();
  }
}

class InputLine extends StatelessWidget {
  const InputLine({super.key, required this.control, required this.onKey, required this.onSend});

  final InputLineControl control;
  final KeyEventResult Function(FocusNode node, KeyEvent event) onKey;
  final VoidCallback onSend;

  static const _height = 50.0;
  static const _font = TextStyle(fontFamily: 'JetBrainsMono', fontSize: 14, height: 1.4);

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final ready = control.isReady;
    return Material(
      color: c.surface,
      child: Container(
        key: const ValueKey('inputLine'),
        alignment: AlignmentDirectional.centerStart,
        constraints: const BoxConstraints(minHeight: _height),
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: c.line)),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: ready
            ? Directionality(
                textDirection: TextDirection.ltr,
                child: Row(
                  children: [
                    const SizedBox(width: 10),
                    Icon(Icons.chevron_right_rounded, size: 20, color: c.brand),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Focus(
                        canRequestFocus: false,
                        skipTraversal: true,
                        onKeyEvent: onKey,
                        child: TextField(
                          key: const ValueKey('inputLineField'),
                          controller: control.text,
                          focusNode: control.focus,
                          minLines: 1,
                          maxLines: 4,
                          keyboardType: TextInputType.text,
                          textInputAction: TextInputAction.send,
                          autocorrect: false,
                          enableSuggestions: false,
                          enableIMEPersonalizedLearning: false,
                          textDirection: TextDirection.ltr,
                          style: _font.copyWith(color: c.ink),
                          inputFormatters: [_HeldKeys(control)],
                          onEditingComplete: () {},
                          onSubmitted: (_) => onSend(),
                          decoration: InputDecoration(
                            isCollapsed: true,
                            filled: false,
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            hintText: t.inputLineHint,
                            hintStyle: Theme.of(
                              context,
                            ).textTheme.bodyMedium!.copyWith(color: c.muted, fontSize: 14, height: 1.4),
                            hintTextDirection: Directionality.of(context),
                            contentPadding: const EdgeInsets.symmetric(vertical: 10),
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('inputLineSend'),
                      tooltip: t.inputLineSend,
                      icon: Icon(Icons.keyboard_return_rounded, size: 20, color: c.brand),
                      onPressed: onSend,
                    ),
                  ],
                ),
              )
            : Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0, end: 1),
                  duration: const Duration(milliseconds: 700),
                  curve: const Interval(0.7, 1),
                  builder: (context, opacity, text) => Opacity(opacity: opacity, child: text),
                  child: Text(
                    control.session.atPasswordPrompt ? t.inputLinePassword : t.inputLineBusy,
                    key: const ValueKey('inputLineAside'),
                    style: TextStyle(color: c.muted, fontSize: 13),
                  ),
                ),
              ),
      ),
    );
  }
}

class _HeldKeys extends TextInputFormatter {
  _HeldKeys(this.control);

  final InputLineControl control;

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final modifiers = control.session.modifiers;
    if (modifiers.ctrl == Latch.off && modifiers.alt == Latch.off) return newValue;
    final typed = newValue.text.length - oldValue.text.length;
    final end = newValue.selection.end;
    if (typed != 1 || end < 1) return newValue;
    final character = newValue.text.substring(end - 1, end);
    scheduleMicrotask(() {
      if (modifiers.ctrl != Latch.off && control.ctrlWith(character)) {
        modifiers.take();
      } else {
        control.session.terminal.textInput(character);
      }
    });
    return oldValue;
  }
}
