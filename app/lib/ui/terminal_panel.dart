import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xterm/xterm.dart';

import '../l10n/app_localizations.dart';
import '../platform/open_link.dart';
import '../platform/shake.dart';
import '../settings/shortcuts.dart';
import '../ssh/autocomplete.dart';
import '../ssh/ssh_connector.dart';
import '../ssh/terminal_session.dart';
import '../terminal/key_bar_layout.dart';
import '../terminal/keyword_highlighter.dart';
import '../terminal/sticky_modifiers.dart';
import '../terminal/terminal_options.dart';
import '../terminal/terminal_search.dart';
import '../terminal/terminal_text.dart';
import '../terminal/terminal_themes.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/outside_text.dart';
import 'connection_log_view.dart';
import 'input_line.dart';
import 'mosh_silence.dart';
import 'password_picker.dart';
import 'paste_dialog.dart';
import 'server_usage_view.dart' show UsageSummary;
import 'sign_in_form.dart' show canSignInAnotherWay;
import 'snippet_run.dart' show snippetCommandToRun;
import 'suggestion_popup.dart';
import 'terminal_appearance.dart';
import 'terminal_colors.dart';
import 'terminal_for_readers.dart';
import 'terminal_key_bar.dart';
import 'terminal_suggestions.dart';
import 'touch_selection.dart';

class TerminalPanel extends StatefulWidget {
  TerminalPanel({
    super.key,
    required this.session,
    required this.showKeyBar,
    bool? showStatusLine,
    required this.onReconnect,
    this.onClose,
    TerminalTheme? theme,
    this.fontSize = defaultFontSize,
    this.snippets = const [],
    this.identities = const [],
    this.mayShowPasswords = true,
    this.savedCommands,
    this.options = const TerminalOptions(),
    this.focusNode,
    this.isAppShortcut,
    this.shortcuts = const AppShortcuts(),
    this.notice,
    this.onSignInAgain,
    this.onEditHost,
    this.onPlainSsh,
    this.onSnippets,
    this.onHistory,
    this.onUsage,
    this.onAppearance,
    this.onKeypad,
    this.onAttach,
    this.onPasteFiles,
    this.openLink = openLinkOutside,
  }) : theme = theme ?? terminalThemes.first.theme,
       showStatusLine = showStatusLine ?? !showKeyBar;

  final TerminalSession session;

  final bool showKeyBar;
  final bool showStatusLine;
  final VoidCallback onReconnect;
  final VoidCallback? onClose;
  final TerminalTheme theme;
  final double fontSize;
  final List<SnippetEntry> snippets;
  final List<IdentityEntry> identities;
  final bool mayShowPasswords;
  final List<String> Function()? savedCommands;

  final TerminalOptions options;

  final FocusNode? focusNode;
  final bool Function(KeyEvent event)? isAppShortcut;
  final AppShortcuts shortcuts;
  final Widget? notice;

  final VoidCallback? onSignInAgain;
  final VoidCallback? onEditHost;
  final VoidCallback? onPlainSsh;
  final VoidCallback? onSnippets;
  final VoidCallback? onHistory;
  final VoidCallback? onUsage;
  final VoidCallback? onAppearance;
  final VoidCallback? onKeypad;
  final VoidCallback? onAttach;
  final Future<bool> Function()? onPasteFiles;
  final OpenLink openLink;

  @override
  State<TerminalPanel> createState() => _TerminalPanelState();
}

class _TerminalPanelState extends State<TerminalPanel> with WidgetsBindingObserver {
  TerminalSession get session => widget.session;

  static const _maxProgramCopy = 256 * 1024;
  static const _padding = 8.0;

  final _view = GlobalKey<TerminalViewState>();
  final _scroll = ScrollController();
  final _searchField = TextEditingController();
  final _searchFocus = FocusNode();
  FocusNode? _ownFocus;
  FocusNode get _terminalFocus => widget.focusNode ?? (_ownFocus ??= FocusNode());
  late final _search = TerminalSearch(session.terminal, session.controller);
  late final _input = InputLineControl(
    session,
    terminalFocus: () => _terminalFocus,
    isTyping: () => !widget.showKeyBar || _hardwareKeyboard || _keyboardHeight > 0,
    earlierCommands: () => _earlierCommands,
  );
  bool _searching = false;
  KeywordHighlighter? _keywords;

  bool _flash = false;
  Timer? _flashTimer;
  Timer? _copyTimer;
  String? _copied;
  bool _selected = false;

  bool _keypad = false;
  bool _hardwareKeyboard = false;
  double _keyboardHeight = 0;
  Offset? _touchedAt;
  double _pinchedFrom = 0;

  List<Suggestion> _suggestions = const [];
  String? _suggestedFor;
  int _marked = -1;
  ({int line, int column})? _popupAt;
  int? _dismissedLine;

  Offset? _pointer;
  TerminalLink? _linkUnderPointer;
  TerminalHighlight? _linkMark;
  StreamSubscription<void>? _shakes;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_modifierChanged);
    session.terminal.onBell = _bell;
    session.terminal.onPrivateOSC = _programSequence;
    _terminalFocus.addListener(_focusMoved);
    _input.focus.addListener(_followShakes);
    _input.on = widget.options.inputLine;
    session.panel = (
      focus: _focus,
      run: (command) => _actionOf(command)?.call(),
      press: _press,
      arrows: () => _arrows,
      draft: _input,
      endWord: _endWord,
    );
    session.controller.addListener(_selectionChanged);
    session.modifiers.addListener(_endWord);
    _highlightKeywords();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _keyboardHeight = View.of(context).viewInsets.bottom;
      session.followTyping(widget.options.autocomplete);
    });
  }

  @override
  void didUpdateWidget(TerminalPanel old) {
    super.didUpdateWidget(old);
    if (old.focusNode != widget.focusNode) {
      (old.focusNode ?? _ownFocus)?.removeListener(_focusMoved);
      _terminalFocus.addListener(_focusMoved);
    }
    _followShakes();
    final inputLineChanged = old.options.inputLine != widget.options.inputLine;
    final keywordsChanged = old.options.keywords != widget.options.keywords;
    if (!keywordsChanged && !inputLineChanged && old.options.autocomplete == widget.options.autocomplete) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (keywordsChanged) _highlightKeywords();
      _input.on = widget.options.inputLine;
      session.followTyping(widget.options.autocomplete);
    });
  }

  void _focus() => _input.isReady ? _input.focus.requestFocus() : _terminalFocus.requestFocus();

  void _focusMoved() {
    _followShakes();
    _input.takeFocus();
  }

  @override
  void didChangeMetrics() {
    if (!mounted) return;
    final height = View.of(context).viewInsets.bottom;
    final risen = height > _keyboardHeight;
    _keyboardHeight = height;
    if (risen) _input.takeFocus();
    if (!risen || !(_hardwareKeyboard || _keypad)) return;
    setState(() {
      _keypad = false;
      _hardwareKeyboard = false;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _followShakes();

  void _followShakes() {
    final wanted =
        shakesSupported &&
        widget.options.shake != null &&
        (_terminalFocus.hasFocus || _input.focus.hasFocus) &&
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.paused &&
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.hidden;
    if (wanted == (_shakes != null)) return;
    _shakes?.cancel();
    _shakes = wanted ? shakes.listen((_) => _shaken()) : null;
  }

  void _shaken() {
    final key = widget.options.shake;
    if (key != null && session.state == SessionState.connected) _press(key);
  }

  void _highlightKeywords() {
    _keywords?.dispose();
    final keywords = widget.options.keywords;
    _keywords = keywords == null ? null : (KeywordHighlighter(session.terminal, session.controller, keywords)..scan());
  }

  void _bell() {
    switch (widget.options.bell) {
      case BellMode.none:
        return;
      case BellMode.sound:
        SystemSound.play(SystemSoundType.alert);
      case BellMode.visual:
        if (!mounted) return;
        setState(() => _flash = true);
        _flashTimer?.cancel();
        _flashTimer = Timer(const Duration(milliseconds: 150), () {
          if (mounted) setState(() => _flash = false);
        });
    }
  }

  void _programSequence(String code, List<String> arguments) {
    if (arguments.lastOrNull == '?' && code != '52') return _tellColor(code, arguments);
    if (code != '52' || !widget.options.programClipboard || arguments.length < 2) return;
    final encoded = arguments[1];
    if (encoded.isEmpty || encoded == '?' || encoded.length > _maxProgramCopy * 4 ~/ 3 + 4) return;
    final String text;
    try {
      text = utf8.decode(base64.decode(base64.normalize(encoded)), allowMalformed: true);
    } on FormatException {
      return;
    }
    if (text.isEmpty) return;
    Clipboard.setData(ClipboardData(text: text));
    _tellCopied();
  }

  void _tellColor(String code, List<String> arguments) {
    final theme = widget.theme;
    final color = switch ((code, int.tryParse(arguments.first))) {
      ('10', _) => theme.foreground,
      ('11', _) => theme.background,
      ('12', _) => theme.cursor,
      ('4', final index?) => PaletteBuilder(theme).paletteColor(index),
      _ => null,
    };
    if (color == null) return;
    final asked = [code, ...arguments.take(arguments.length - 1)].join(';');
    final spec = programColorSpec(color.toARGB32() & 0xffffff);
    session.terminal.onOutput?.call('\x1b]$asked;$spec\x1b\\');
  }

  void _selectionChanged() {
    final wasSelected = _selected;
    final selected = _selected = session.controller.selection != null;
    if (wasSelected && !selected) {
      _copied = null;
      _copyTimer?.cancel();
      if (_touchedAt != null) setState(() => _touchedAt = null);
    }
    if (!selected || !widget.options.copyOnSelect) return;
    _copyTimer?.cancel();
    _copyTimer = Timer(const Duration(milliseconds: 300), () {
      final text = session.selectedText;
      if (text == null || text.isEmpty || text == _copied) return;
      _copied = text;
      Clipboard.setData(ClipboardData(text: text));
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    HardwareKeyboard.instance.removeHandler(_modifierChanged);
    _terminalFocus.removeListener(_focusMoved);
    _input.dispose();
    _shakes?.cancel();
    _keywords?.dispose();
    _flashTimer?.cancel();
    _copyTimer?.cancel();
    session.controller.removeListener(_selectionChanged);
    session.modifiers.removeListener(_endWord);
    if (session.terminal.onBell == _bell) session.terminal.onBell = null;
    if (session.terminal.onPrivateOSC == _programSequence) session.terminal.onPrivateOSC = null;
    session.panel = null;
    _linkMark?.dispose();
    _search.dispose();
    _scroll.dispose();
    _searchField.dispose();
    _searchFocus.dispose();
    _ownFocus?.dispose();
    super.dispose();
  }

  void _tellCopied() {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(AppLocalizations.of(context).copied), duration: const Duration(seconds: 1)));
  }

  Future<void> _copy() async {
    final text = session.selectedText;
    if (text == null || text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    session.controller.clearSelection();
    _tellCopied();
  }

  Future<void> _paste() async {
    if (widget.onPasteFiles case final pasteFiles? when session.state == SessionState.connected) {
      if (await pasteFiles()) return _pasted();
    }
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text == null || text.isEmpty || !mounted || session.state != SessionState.connected) return;
    _pasted();
    final runsLines = session.runsPastedLines && linesOf(text).length > 1;
    if (runsLines && widget.options.confirmMultilinePaste && !await confirmLines(context, text)) return;
    session.paste(text);
    _toEnd();
  }

  void _pasted() {
    if (!mounted || _touchedAt == null) return;
    session.controller.clearSelection();
    setState(() => _touchedAt = null);
  }

  void _toEnd() {
    if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
  }

  void _selectAll() {
    final buffer = session.terminal.buffer;
    session.controller.setSelection(
      buffer.createAnchor(0, 0),
      buffer.createAnchor(session.terminal.viewWidth, buffer.lines.length - 1),
    );
    _touchedAt ??= widget.showKeyBar ? Offset.zero : null;
    setState(() {});
  }

  void _clear() {
    session.controller.clearSelection();
    session.clear();
    _toEnd();
  }

  double get _fontSize => session.textSize.value ?? widget.fontSize;

  void _resize(double size) => session.textSize.value = size.clamp(minFontSize, maxFontSize);

  void _openSearch() {
    setState(() => _searching = true);
    _searchFocus.requestFocus();
    _searchField.selection = TextSelection(baseOffset: 0, extentOffset: _searchField.text.length);
    if (_searchField.text.isNotEmpty) _find(_searchField.text);
  }

  void _closeSearch() {
    _search.stop();
    setState(() => _searching = false);
    _focus();
  }

  void _find(String query) {
    _search.find(query, widget.theme);
    _reveal();
  }

  void _step(int by) {
    _search.step(by);
    _reveal();
  }

  void _reveal() {
    final hit = _search.current;
    final view = _view.currentState;
    if (hit == null || view == null || !_scroll.hasClients) return;
    final top = (hit.begin.y - session.terminal.viewHeight ~/ 3) * view.renderTerminal.lineHeight;
    _scroll.jumpTo(top.clamp(0.0, _scroll.position.maxScrollExtent));
  }

  VoidCallback? get _attach => session.state == SessionState.connected ? widget.onAttach : null;

  VoidCallback? get _typePassword =>
      session.state == SessionState.connected && savedPasswords(session, widget.identities).isNotEmpty
      ? _choosePassword
      : null;

  Future<void> _choosePassword() =>
      choosePassword(context, session, widget.identities, mayShow: widget.mayShowPasswords);

  Set<KeyAction> get _keyActions => {
    if (widget.onSnippets != null) KeyAction.snippets,
    if (widget.onHistory != null) KeyAction.history,
    if (widget.onAppearance != null) KeyAction.appearance,
    KeyAction.paste,
    if (widget.onAttach != null) KeyAction.attach,
    KeyAction.password,
    KeyAction.clear,
  };

  void _endWord() => _view.currentState?.endComposing();

  void _press(BarKey key) {
    _endWord();
    switch (key.action) {
      case KeyAction.snippets:
        return widget.onSnippets?.call();
      case KeyAction.history:
        return widget.onHistory?.call();
      case KeyAction.appearance:
        return widget.onAppearance?.call();
      case KeyAction.paste:
        _paste();
        return;
      case KeyAction.attach:
        return widget.onAttach?.call();
      case KeyAction.password:
        _choosePassword();
        return;
      case KeyAction.clear:
        return _clear();
      case null:
    }
    switch (key.sticky) {
      case StickyKey.ctrl:
        return session.modifiers.tapCtrl();
      case StickyKey.alt:
        return session.modifiers.tapAlt();
      case null:
    }
    final held = session.modifiers.take();
    final ctrl = key.ctrl || held.ctrl;
    final alt = key.alt || held.alt;
    if (key.key case final terminalKey?) {
      _sendKey(terminalKey, ctrl: ctrl, alt: alt, shift: key.shift);
    } else if (key.text case final text? when _input.takesKeys && !ctrl && !alt) {
      _input.insert(text);
    } else if (key.text case final text?) {
      if (ctrl && !alt && _input.ctrlWith(text)) return;
      final typed = ctrl ? controlCharacter(text) ?? text : text;
      session.terminal.textInput(alt ? '\x1b$typed' : typed);
      _toEnd();
    }
  }

  void _sendKey(TerminalKey key, {bool ctrl = false, bool alt = false, bool shift = false}) {
    if (key == TerminalKey.enter && !ctrl && !alt && _input.takesKeys) {
      _sendLine();
      return;
    }
    if (_input.key(key, ctrl: ctrl, alt: alt, shift: shift)) return;
    if (!session.terminal.keyInput(key, ctrl: ctrl, alt: alt, shift: shift)) session.terminal.keyInput(key);
    _toEnd();
  }

  ArrowSlide get _arrows => (speed: widget.options.arrowSpeed.factor, onKey: _gestureKey);

  void _gestureKey(TerminalKey key) {
    _endWord();
    final held = session.modifiers.take();
    _sendKey(key, ctrl: held.ctrl, alt: held.alt);
  }

  void _toggleKeypad() {
    if (widget.onKeypad case final open? when !_keypad) return open();
    if (_keypad) {
      setState(() => _keypad = false);
      _input.hasFocus ? _tellKeyboard('show') : _view.currentState?.requestKeyboard();
      return;
    }
    setState(() => _keypad = true);
    _closeKeyboard();
  }

  void _hideKeyboard() {
    setState(() => _keypad = false);
    _closeKeyboard();
  }

  void _closeKeyboard() => _input.hasFocus ? _tellKeyboard('hide') : _view.currentState?.closeKeyboard();

  static void _tellKeyboard(String command) =>
      unawaited(SystemChannels.textInput.invokeMethod<void>('TextInput.$command'));

  KeyEventResult _lineKeyPressed(FocusNode node, KeyEvent event) {
    final result = _keyPressed(node, event);
    if (result != KeyEventResult.ignored || event is KeyUpEvent) return result;
    final keyboard = HardwareKeyboard.instance;
    final ctrl = keyboard.isControlPressed;
    final copies = ctrl && event.logicalKey == LogicalKeyboardKey.keyC && _input.hasSelection;
    if (copies || keyboard.isAltPressed || keyboard.isShiftPressed) return result;
    final key = keyToTerminalKey(event.logicalKey);
    if (key == TerminalKey.enter || key == TerminalKey.numpadEnter) {
      if (event is KeyDownEvent) _sendLine();
      return KeyEventResult.handled;
    }
    final editsText = !ctrl && key != TerminalKey.arrowUp && key != TerminalKey.arrowDown && key != TerminalKey.tab;
    if (key == null || editsText) return result;
    return _input.key(key, ctrl: ctrl) ? KeyEventResult.handled : result;
  }

  Future<void> _sendLine() async {
    final text = _input.text.text;
    final asks = widget.options.confirmMultilinePaste && linesOf(text).length > 1;
    if (asks && !await confirmLines(context, text)) return;
    if (!mounted || _input.text.text != text) return;
    _input.send();
    _toEnd();
  }

  KeyEventResult _keyPressed(FocusNode node, KeyEvent event) {
    const usbKeyboardPage = 0x07;
    if (widget.showKeyBar && !_hardwareKeyboard && event.physicalKey.usbHidUsage >> 16 == usbKeyboardPage) {
      setState(() {
        _hardwareKeyboard = true;
        _keypad = false;
      });
    }
    final volume = switch (event.logicalKey) {
      LogicalKeyboardKey.audioVolumeUp => widget.options.volumeUp,
      LogicalKeyboardKey.audioVolumeDown => widget.options.volumeDown,
      _ => null,
    };
    if (volume != null) {
      if (event is KeyDownEvent || (event is KeyRepeatEvent && volume.repeats)) _press(volume);
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    if (widget.isAppShortcut?.call(event) ?? false) return KeyEventResult.handled;
    final command = widget.shortcuts.commandFor(event);
    if (command != null && command.runsInTerminal) {
      final action = _actionOf(command);
      if (action == null && command.goesToProgramWhenIdle) return KeyEventResult.ignored;
      if (event is KeyDownEvent || command.repeats) action?.call();
      return KeyEventResult.handled;
    }
    if (_copiesSelection(event)) {
      _takeRepeats(event.physicalKey);
      _copy();
      return KeyEventResult.handled;
    }
    final keyboard = HardwareKeyboard.instance;
    final key = event.logicalKey;
    if (keyboard.isAltPressed && key == LogicalKeyboardKey.f4 && Platform.isWindows) {
      return KeyEventResult.skipRemainingHandlers;
    }
    final run = keyboard.isAltPressed || keyboard.isControlPressed || keyboard.isMetaPressed
        ? null
        : keyboard.isShiftPressed
        ? _markShortcut(key)
        : _suggestionShortcut(key);
    if (run == null) return KeyEventResult.ignored;
    final marks = key == LogicalKeyboardKey.arrowDown || key == LogicalKeyboardKey.arrowUp;
    if (!marks) _takeRepeats(event.physicalKey);
    run();
    return KeyEventResult.handled;
  }

  bool _copiesSelection(KeyEvent event) =>
      KeyChord.pressed(event) == const KeyChord(LogicalKeyboardKey.keyC, ctrl: true) &&
      !(_input.hasFocus && _input.hasSelection) &&
      (session.selectedText?.isNotEmpty ?? false);

  static void _takeRepeats(PhysicalKeyboardKey held) {
    final focus = FocusManager.instance;
    KeyEventResult take(KeyEvent event) {
      if (event.physicalKey != held) return KeyEventResult.ignored;
      if (event is KeyRepeatEvent) return KeyEventResult.handled;
      focus.removeEarlyKeyEventHandler(take);
      return KeyEventResult.ignored;
    }

    focus.addEarlyKeyEventHandler(take);
  }

  VoidCallback? _actionOf(AppCommand command) => switch (command) {
    AppCommand.copy => _copy,
    AppCommand.paste => _paste,
    AppCommand.find => _openSearch,
    AppCommand.clear => _clear,
    AppCommand.largerText => () => _resize(_fontSize + 1),
    AppCommand.smallerText => () => _resize(_fontSize - 1),
    AppCommand.usualText => () => session.textSize.value = null,
    AppCommand.pageUp => _scrolling((view, page) => view.scrollBy(-page)),
    AppCommand.pageDown => _scrolling((view, page) => view.scrollBy(page)),
    AppCommand.toStart => _scrolling((_, _) => _scroll.jumpTo(0)),
    AppCommand.toEnd => _scrolling((_, _) => _toEnd()),
    _ => null,
  };

  VoidCallback? _scrolling(void Function(TerminalViewState view, double page) scroll) {
    final view = _view.currentState;
    if (session.terminal.isUsingAltBuffer || view == null || !_scroll.hasClients) return null;
    return () => scroll(view, _scroll.position.viewportDimension - view.renderTerminal.lineHeight);
  }

  VoidCallback? _markShortcut(LogicalKeyboardKey key) => switch (key) {
    _ when !_choosable => null,
    LogicalKeyboardKey.arrowDown => () => _mark(1),
    LogicalKeyboardKey.arrowUp => () => _mark(-1),
    _ => null,
  };

  bool get _choosable {
    final view = _view.currentState;
    if (_suggestions.isEmpty || view == null || !_scroll.hasClients) return false;
    return !_popsUp || _scroll.position.extentAfter < view.renderTerminal.lineHeight;
  }

  VoidCallback? _suggestionShortcut(LogicalKeyboardKey key) {
    if (!_choosable) return null;
    final chosen = _suggestions[_marked.clamp(0, _suggestions.length - 1)];
    return switch (key) {
      LogicalKeyboardKey.arrowRight when _input.hasFocus ? _input.caretAtEnd : session.commandLine.cursorAtEnd =>
        () => _accept(chosen),
      LogicalKeyboardKey.tab when _marked >= 0 => () => _accept(chosen),
      LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter when _marked >= 0 => () => _accept(chosen),
      LogicalKeyboardKey.arrowDown when _popsUp && (_marked >= 0 || session.line.line != null) => () => _mark(1),
      LogicalKeyboardKey.arrowUp when _popsUp && _marked >= 0 => () => _mark(-1),
      LogicalKeyboardKey.escape => () => setState(() => _dismissedLine = session.line.number),
      _ => null,
    };
  }

  bool get _popsUp => !widget.showKeyBar;

  void _mark(int by) => setState(() => _marked = (_marked < 0 ? 0 : _marked + by) % _suggestions.length);

  List<String> get _earlierCommands => [
    for (final command in [...session.history, ...?widget.savedCommands?.call().reversed, ...session.commands])
      if (!session.showsPassword(command)) command,
  ];

  void _updateSuggestions() {
    final follows =
        session.state == SessionState.connected &&
        session.autocomplete &&
        widget.options.autocomplete &&
        !session.suggestionsPaused &&
        !session.atPasswordPrompt;
    final inLine = _input.isReady && _input.text.text.isNotEmpty;
    final typed = !follows || _dismissedLine == session.line.number
        ? null
        : inLine
        ? _input.text.text
        : session.lineToComplete();
    final choosing = _marked >= 0 && typed == _suggestedFor;
    if (choosing) return;
    _suggestedFor = typed;
    _marked = -1;
    _suggestions = typed == null
        ? const []
        : suggest(
            typed,
            typed.length < shortestTyped ? const [] : _earlierCommands,
            snippets: widget.snippets,
            words: session.wordSuggestions(typed, asksServer: !inLine),
            limit: _popsUp ? 8 : 6,
          );
    if (_suggestions.isNotEmpty && _popupAt?.line != session.line.number) {
      _popupAt = (line: session.line.number, column: session.terminal.buffer.cursorX);
    }
  }

  Widget _besideCommand(Widget bar) => _input.isReady
      ? Align(alignment: Alignment.bottomCenter, child: bar)
      : CustomSingleChildLayout(
          delegate: ClearOfCommand(view: _view, terminal: session.terminal, scroll: _scroll, padding: _padding),
          child: bar,
        );

  Future<void> _accept(Suggestion suggestion) async {
    final snippet = suggestion.snippet;
    if (snippet == null) return session.complete(suggestion.command);
    final t = AppLocalizations.of(context);
    final filled = await snippetCommandToRun(context, snippet, action: t.insertAction);
    if (filled == null || !mounted) return;
    final command = withoutEnterAtEnd(withoutControlKeys(filled));
    if (_input.isReady || linesOf(command).length < 2) return session.complete(command);
    if (!await confirmSnippetLines(context, session, command)) return;
    session.eraseTyped();
    session.paste(command);
  }

  TerminalLink? _linkAt(CellOffset cell) => linkAt(session.terminal, cell);

  void _openLink(TerminalLink link) {
    final address = link.address.trim();
    showLink(
      context,
      Uri.tryParse(address) ?? Uri(path: address),
      shownAs: link.hidesAddress ? link.text.trim() : null,
      open: widget.openLink,
    );
  }

  void _openLinkAt(CellOffset cell) {
    final link = _linkAt(cell);
    if (link != null) _openLink(link);
  }

  bool _modifierChanged(KeyEvent event) {
    if (_pointer != null) _followPointer();
    return false;
  }

  void _followPointer() {
    final view = _view.currentState;
    final pointer = _pointer;
    final link = view == null || pointer == null || !HardwareKeyboard.instance.isControlPressed
        ? null
        : _linkAt(view.renderTerminal.getCellOffset(view.renderTerminal.globalToLocal(pointer)));
    if (link?.span == _linkUnderPointer?.span && link?.address == _linkUnderPointer?.address) return;
    _linkMark?.dispose();
    _linkMark = link == null
        ? null
        : session.controller.highlight(
            p1: session.terminal.buffer.createAnchorFromOffset(link.span.begin),
            p2: session.terminal.buffer.createAnchorFromOffset(link.span.end),
            color: widget.theme.foreground.withValues(alpha: 0.22),
          );
    setState(() => _linkUnderPointer = link);
  }

  Future<void> _openMenu(Offset position, {CellOffset? cell}) async {
    final t = AppLocalizations.of(context);
    final connected = session.state == SessionState.connected;
    final link = cell == null ? null : _linkAt(cell);
    PopupMenuItem<VoidCallback> item(String id, IconData icon, String label, VoidCallback run) => PopupMenuItem(
      key: ValueKey('terminal-$id'),
      value: run,
      child: Row(
        children: [
          Icon(icon, size: 20, color: context.colors.muted),
          const SizedBox(width: 12),
          Flexible(child: Text(label)),
        ],
      ),
    );
    final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
    final run = await showMenu<VoidCallback>(
      context: context,
      position: RelativeRect.fromRect(position & Size.zero, Offset.zero & overlay.size),
      items: [
        if (link != null) item('openLink', Icons.open_in_new_rounded, t.openLink, () => _openLink(link)),
        if (session.selectedText?.isNotEmpty ?? false) item('copy', Icons.copy_rounded, t.copy, _copy),
        if (connected) item('paste', Icons.content_paste_rounded, t.paste, _paste),
        if (_attach case final attach?) item('attach', keyActionIcon(KeyAction.attach), t.attachFiles, attach),
        if (_typePassword case final typePassword?)
          item('password', keyActionIcon(KeyAction.password), t.savedPasswords, typePassword),
        item('selectAll', Icons.select_all_rounded, t.selectAll, _selectAll),
        item('find', Icons.search_rounded, t.searchTerminal, _openSearch),
        item('clear', Icons.cleaning_services_outlined, t.clearTerminal, _clear),
        const PopupMenuDivider(),
        if (widget.options.autocomplete && session.container == null)
          item(
            'suggestions',
            session.suggestionsPaused ? Icons.lightbulb_outline_rounded : Icons.lightbulb_rounded,
            session.suggestionsPaused ? t.resumeSuggestions : t.pauseSuggestions,
            () => session.suggestionsPaused = !session.suggestionsPaused,
          ),
        _TextSizeEntry(session: session, defaultSize: widget.fontSize),
        if (widget.onAppearance case final open?)
          item('appearance', Icons.palette_outlined, t.terminalSettingsTitle, open),
      ],
    );
    if (run != null && mounted) run();
  }

  void _rightClicked(TapDownDetails details, CellOffset cell) {
    if (session.selectedText?.isNotEmpty ?? false) {
      _copy();
    } else if (widget.options.rightClickPaste) {
      _paste();
    } else {
      _openMenu(details.globalPosition, cell: cell);
    }
  }

  Widget _terminal() {
    final options = widget.options;
    return MouseRegion(
      onHover: (event) {
        _pointer = event.position;
        if (HardwareKeyboard.instance.isControlPressed || _linkUnderPointer != null) _followPointer();
      },
      onExit: (_) {
        _pointer = null;
        _followPointer();
      },
      child: ClipRect(
        child: TerminalForReaders(
          view: _view,
          terminal: session.terminal,
          scroll: _scroll,
          child: TerminalView(
            key: _view,
            session.terminal,
            controller: session.controller,
            scrollController: _scroll,
            focusNode: _terminalFocus,
            theme: widget.theme,
            textStyle: TerminalStyle(
              fontFamily: options.fontFamily,
              fontFamilyFallback: [...options.fontFallback, ...const TerminalStyle().fontFamilyFallback],
              fontSize: _fontSize,
              height: options.lineHeight,
            ),
            cursorType: options.cursor,
            mouseCursor: _linkUnderPointer == null ? SystemMouseCursors.text : SystemMouseCursors.click,
            padding: const EdgeInsets.all(_padding),
            autofocus: true,
            deleteDetection: defaultTargetPlatform == TargetPlatform.android,
            shortcuts: const {},
            onKeyEvent: _keyPressed,
            onTapUp: (_, _) {
              if (_touchedAt != null) setState(() => _touchedAt = null);
            },
            onSecondaryTapDown: _rightClicked,
            isLink: (cell) => _linkAt(cell) != null,
            onLinkOpen: _openLinkAt,
            onZoomWheel: (direction) => _resize(_fontSize + direction),
            touch: TerminalTouchGestures(
              dragSendsArrows: options.gestureArrows,
              doubleTapSendsTab: options.gestureDoubleTapTab,
              twoFingersSendPages: options.gestureTwoFingers,
              arrowSpeed: options.arrowSpeed.factor,
              onThreeFingerTap: options.gestureThreeFingers ? _paste : null,
              onKey: _gestureKey,
              onZoomStart: () => _pinchedFrom = _fontSize,
              onZoom: (scale) => _resize((_pinchedFrom * scale * 2).round() / 2),
              onSelected: (at) => setState(() => _touchedAt = at),
            ),
          ),
        ),
      ),
    );
  }

  Widget _touchSelection(Offset at) {
    final selection = session.controller.selection?.normalized;
    final cell = selection?.begin ?? _view.currentState?.renderTerminal.getCellOffset(at);
    return Positioned.fill(
      child: TouchSelection(
        view: _view,
        terminal: session.terminal,
        controller: session.controller,
        scroll: _scroll,
        at: at,
        onCopy: _copy,
        onPaste: session.state == SessionState.connected ? _paste : null,
        onSelectAll: _selectAll,
        onAttach: _hardwareKeyboard ? _attach : null,
        onPassword: _hardwareKeyboard ? _typePassword : null,
        onOpenLink: cell == null || _linkAt(cell) == null ? null : () => _openLinkAt(cell),
      ),
    );
  }

  List<Widget> _statusButtons(AppLocalizations t) => [
    if (session.state == SessionState.connected)
      _StatusButton(
        key: const ValueKey('terminalSearch'),
        name: t.searchTerminal,
        icon: Icons.search_rounded,
        onPressed: _openSearch,
      ),
    Builder(
      builder: (button) => _StatusButton(
        key: const ValueKey('terminalMenu'),
        name: t.settingsTerminal,
        icon: Icons.tune_rounded,
        onPressed: () => _openMenu((button.findRenderObject()! as RenderBox).localToGlobal(Offset.zero)),
      ),
    ),
  ];

  @override
  Widget build(BuildContext context) => InTerminalColors(
    theme: context.shape.phone ? widget.theme : null,
    child: Builder(builder: _panel),
  );

  Widget _panel(BuildContext context) {
    final appDirection = Directionality.of(context);
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final theme = widget.theme;
    return ListenableBuilder(
      listenable: Listenable.merge([session, session.textSize, _input]),
      builder: (context, _) {
        _updateSuggestions();
        final connected = session.state == SessionState.connected;
        final username = connected ? session.offeredUsername : null;
        final passwords = connected ? passwordOffers(session, widget.identities) : const <PasswordOffer>[];
        final showsBar = widget.showKeyBar && connected && !_hardwareKeyboard;
        final arrowSlide = _arrows;
        return Directionality(
          textDirection: TextDirection.ltr,
          child: ColoredBox(
            color: theme.background,
            child: Column(
              children: [
                if (_searching)
                  Directionality(
                    textDirection: appDirection,
                    child: ListenableBuilder(
                      listenable: _search,
                      builder: (context, _) => _SearchBar(
                        field: _searchField,
                        focus: _searchFocus,
                        count: _search.isEmpty
                            ? ''
                            : _search.count == 0
                            ? t.noMatches
                            : t.matchOf(_search.position, _search.count),
                        onChanged: _find,
                        onNext: () => _step(1),
                        onPrevious: () => _step(-1),
                        onClose: _closeSearch,
                      ),
                    ),
                  ),
                if (widget.notice case final notice?) Directionality(textDirection: appDirection, child: notice),
                Expanded(
                  child: Stack(
                    children: [
                      Positioned.fill(child: _terminal()),
                      if (_flash)
                        Positioned.fill(
                          child: IgnorePointer(
                            child: ColoredBox(
                              key: const ValueKey('bellFlash'),
                              color: theme.foreground.withValues(alpha: 0.12),
                            ),
                          ),
                        ),
                      if (!widget.showStatusLine)
                        if (session.silence case final silence?)
                          Positioned(
                            top: 8,
                            left: 12,
                            child: _SilenceMark(text: lastContactText(t, silence), direction: appDirection),
                          ),
                      if (_popsUp && _suggestions.isNotEmpty)
                        Positioned.fill(
                          child: ListenableBuilder(
                            listenable: Listenable.merge([_terminalFocus, _input.focus]),
                            builder: (context, popup) =>
                                _terminalFocus.hasFocus || _input.hasFocus ? popup! : const SizedBox.shrink(),
                            child: Directionality(
                              textDirection: appDirection,
                              child: SuggestionPopup(
                                view: _view,
                                terminal: session.terminal,
                                scroll: _scroll,
                                padding: _padding,
                                suggestions: _suggestions,
                                marked: _marked,
                                onSuggestion: _accept,
                                column: _popupAt!.column,
                                inCorner: _input.isReady,
                              ),
                            ),
                          ),
                        ),
                      if (!_popsUp && _suggestions.isNotEmpty)
                        Positioned.fill(
                          child: Directionality(
                            textDirection: appDirection,
                            child: _besideCommand(
                              SuggestionBar(
                                key: const ValueKey('suggestionBar'),
                                suggestions: _suggestions,
                                marked: _marked,
                                showsKeys: _hardwareKeyboard,
                                onSuggestion: _accept,
                              ),
                            ),
                          ),
                        ),
                      if (_linkUnderPointer case final link?)
                        Positioned(
                          left: 8,
                          right: 8,
                          bottom: 6,
                          child: IgnorePointer(
                            child: Align(
                              alignment: Alignment.bottomLeft,
                              child: Container(
                                key: const ValueKey('linkHint'),
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                decoration: BoxDecoration(
                                  color: c.surface,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: c.line),
                                ),
                                child: Text(
                                  link.address,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  textDirection: TextDirection.ltr,
                                  style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, color: c.ink),
                                ),
                              ),
                            ),
                          ),
                        ),
                      if (session.state != SessionState.connected)
                        Positioned.fill(
                          left: 12,
                          right: 12,
                          top: 12,
                          bottom: 12,
                          child: Align(
                            alignment: Alignment.bottomCenter,
                            child: Directionality(
                              textDirection: appDirection,
                              child: _StatusBanner(
                                session: session,
                                onReconnect: widget.onReconnect,
                                onClose: widget.onClose,
                                onSignInAgain: widget.onSignInAgain,
                                onEditHost: widget.onEditHost,
                                onPlainSsh: widget.onPlainSsh,
                              ),
                            ),
                          ),
                        ),
                      if (_touchedAt case final at?)
                        Positioned.fill(
                          child: Directionality(
                            textDirection: appDirection,
                            child: Stack(children: [_touchSelection(at)]),
                          ),
                        ),
                    ],
                  ),
                ),
                if (username != null || passwords.isNotEmpty)
                  Directionality(
                    textDirection: appDirection,
                    child: SignInBar(
                      username: username,
                      onUsername: session.fillUsername,
                      passwords: passwords,
                      onPassword: session.fillPassword,
                    ),
                  ),
                if (_input.isShown)
                  Directionality(
                    textDirection: appDirection,
                    child: InputLine(control: _input, onKey: _lineKeyPressed, onSend: _sendLine),
                  ),
                if (showsBar)
                  Directionality(
                    textDirection: appDirection,
                    child: TerminalKeyBar(
                      layout: widget.options.keyBar ?? KeyBarLayout.standard,
                      modifiers: session.modifiers,
                      actions: _keyActions,
                      keypadShown: _keypad,
                      onKey: _press,
                      onKeypad: _toggleKeypad,
                      onHideKeyboard: _hideKeyboard,
                      arrowSlide: arrowSlide,
                    ),
                  ),
                if (showsBar && _keypad)
                  Directionality(
                    textDirection: appDirection,
                    child: TerminalKeypad(modifiers: session.modifiers, onKey: _press, arrowSlide: arrowSlide),
                  ),
                if (widget.showStatusLine)
                  InTerminalColors(
                    theme: theme,
                    child: _StatusLine(
                      session: session,
                      appDirection: appDirection,
                      height: widget.showKeyBar ? 40 : 28,
                      buttons: _statusButtons(t),
                      onUsage: widget.onUsage,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _SilenceMark extends StatelessWidget {
  const _SilenceMark({required this.text, required this.direction});

  final String text;
  final TextDirection direction;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return DecoratedBox(
      key: const ValueKey('lastContact'),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.line),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          textDirection: direction,
          children: [
            Icon(Icons.cloud_off_rounded, size: 16, color: c.danger),
            const SizedBox(width: 6),
            Text(
              text,
              textDirection: direction,
              style: TextStyle(color: c.ink, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }
}

class _TextSizeEntry extends PopupMenuEntry<VoidCallback> {
  const _TextSizeEntry({required this.session, required this.defaultSize});

  final TerminalSession session;
  final double defaultSize;

  @override
  double get height => 56;

  @override
  bool represents(VoidCallback? value) => false;

  @override
  State<_TextSizeEntry> createState() => _TextSizeEntryState();
}

class _TextSizeEntryState extends State<_TextSizeEntry> {
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 4, 4),
    child: TextSizeRow(session: widget.session, defaultSize: widget.defaultSize),
  );
}

class _SearchBar extends StatelessWidget {
  const _SearchBar({
    required this.field,
    required this.focus,
    required this.count,
    required this.onChanged,
    required this.onNext,
    required this.onPrevious,
    required this.onClose,
  });

  final TextEditingController field;
  final FocusNode focus;
  final String count;
  final ValueChanged<String> onChanged;
  final VoidCallback onNext;
  final VoidCallback onPrevious;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return Material(
      color: c.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.escape): onClose,
            const SingleActivator(LogicalKeyboardKey.enter): onNext,
            const SingleActivator(LogicalKeyboardKey.enter, shift: true): onPrevious,
          },
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('terminalSearchField'),
                  controller: field,
                  focusNode: focus,
                  textDirection: TextDirection.ltr,
                  autocorrect: false,
                  textAlignVertical: TextAlignVertical.center,
                  onChanged: onChanged,
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: t.searchTerminal,
                    prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Text(
                count,
                key: const ValueKey('terminalSearchCount'),
                style: TextStyle(color: c.muted),
              ),
              IconButton(tooltip: t.previousMatch, onPressed: onPrevious, icon: const Icon(Icons.keyboard_arrow_up)),
              IconButton(tooltip: t.nextMatch, onPressed: onNext, icon: const Icon(Icons.keyboard_arrow_down)),
              IconButton(tooltip: t.closeSearch, onPressed: onClose, icon: const Icon(Icons.close_rounded)),
            ],
          ),
        ),
      ),
    );
  }
}

/// What a connection failure tells the user.
String connectProblemText(AppLocalizations t, ConnectProblem problem) => switch (problem) {
  ConnectProblem.unreachable => t.errConnUnreachable,
  ConnectProblem.timeout => t.errConnTimeout,
  ConnectProblem.authFailed => t.errConnAuthFailed,
  ConnectProblem.hostKeyRejected => t.errConnHostKeyRejected,
  ConnectProblem.keyInvalid => t.errConnKeyInvalid,
  ConnectProblem.keyPassphraseRequired => t.errConnKeyPassphraseRequired,
  ConnectProblem.keyPassphraseWrong => t.errConnKeyPassphraseWrong,
  ConnectProblem.keyNotConfirmed => t.errConnKeyNotConfirmed,
  ConnectProblem.keyUnavailable => t.errConnKeyUnavailable,
  ConnectProblem.keyGone => t.errConnKeyGone,
  ConnectProblem.disconnected => t.errConnDisconnected,
  ConnectProblem.noCommonAlgorithm => t.errConnNoCommonAlgorithm,
  ConnectProblem.localShellFailed => t.errLocalShell,
  ConnectProblem.serialFailed => t.errSerial,
  ConnectProblem.relayOffline => t.errRelayOffline,
  ConnectProblem.relayMissing => t.errRelayMissing,
  ConnectProblem.relayNotAllowed => t.errRelayNotAllowed,
  ConnectProblem.relayTurnedOff => t.errRelayTurnedOff,
  ConnectProblem.relayFull => t.errRelayFull,
  ConnectProblem.relayRateLimited => t.errRelayRateLimited,
  ConnectProblem.relayServerFailing => t.errRelayServerFailing,
  ConnectProblem.relayRefused => t.errRelayRefused,
  ConnectProblem.relayUnsupported => t.errRelayUnsupported,
  ConnectProblem.moshIndirect => t.errMoshIndirect,
  ConnectProblem.moshMissing => t.errMoshMissing,
  ConnectProblem.moshFailed => t.errMoshFailed,
  ConnectProblem.moshBlocked => t.errMoshBlocked,
  ConnectProblem.noFreeChannel => t.errNoFreeChannel,
};

class _StatusBanner extends StatefulWidget {
  const _StatusBanner({
    required this.session,
    required this.onReconnect,
    this.onClose,
    this.onSignInAgain,
    this.onEditHost,
    this.onPlainSsh,
  });

  final TerminalSession session;
  final VoidCallback onReconnect;
  final VoidCallback? onClose;

  final VoidCallback? onSignInAgain;
  final VoidCallback? onEditHost;
  final VoidCallback? onPlainSsh;

  @override
  State<_StatusBanner> createState() => _StatusBannerState();
}

class _StatusBannerState extends State<_StatusBanner> {
  var _details = false;

  @override
  Widget build(BuildContext context) {
    final _StatusBanner(:session, :onReconnect) = widget;
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final log = session.connectionLog;
    final connecting = session.state == SessionState.connecting;
    final reconnectIn = session.reconnectIn;
    final message = connecting
        ? t.connectingTo(session.target.label)
        : switch (session.problem) {
            null => t.disconnected,
            final problem => connectProblemText(t, problem),
          };
    final via = session.problemVia;
    final shown = !connecting && session.problem != null && via != null ? t.errConnVia(via, message) : message;

    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line),
        boxShadow: [BoxShadow(color: c.shadow, blurRadius: 18, offset: const Offset(0, 6))],
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
        child: LayoutBuilder(
          builder: (context, box) {
            final status = Row(
              children: [
                if (connecting)
                  const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.5))
                else
                  Icon(
                    session.problem == null ? Icons.link_off : Icons.error_outline,
                    color: session.problem == null ? c.muted : c.danger,
                  ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    reconnectIn == null ? shown : '$shown ${t.reconnectingIn(reconnectIn, session.reconnectAttempt)}',
                    key: const ValueKey('sessionStatus'),
                    style: TextStyle(color: c.ink),
                  ),
                ),
              ],
            );
            final buttons = [
              ListenableBuilder(
                listenable: log,
                builder: (context, _) => log.entries.isEmpty
                    ? const SizedBox.shrink()
                    : TextButton(
                        key: const ValueKey('connectionDetails'),
                        onPressed: () => setState(() => _details = !_details),
                        child: Text(_details ? t.hideConnectionDetails : t.connectionDetails),
                      ),
              ),
              if (_details)
                TextButton(
                  key: const ValueKey('copyConnectionLog'),
                  onPressed: () => _copyLog(t),
                  child: Text(t.copyConnectionLog),
                ),
              if (session.failedToConnect && reconnectIn == null && widget.onEditHost != null)
                TextButton(
                  key: const ValueKey('editFailedHost'),
                  onPressed: widget.onEditHost,
                  child: Text(t.editHost),
                ),
              if (!connecting && widget.onSignInAgain != null && canSignInAnotherWay(session))
                TextButton(
                  key: const ValueKey('signInAgain'),
                  onPressed: widget.onSignInAgain,
                  child: Text(t.signInAnotherWay),
                ),
              if (!connecting && widget.onPlainSsh != null && (session.problem?.isMosh ?? false))
                TextButton(
                  key: const ValueKey('plainSsh'),
                  onPressed: widget.onPlainSsh,
                  child: Text(t.connectWithSsh),
                ),
              if (reconnectIn != null)
                TextButton(
                  key: const ValueKey('cancelReconnect'),
                  onPressed: session.cancelReconnect,
                  child: Text(t.cancel),
                ),
              if (!connecting && reconnectIn == null && widget.onClose != null)
                TextButton(key: const ValueKey('closeEnded'), onPressed: widget.onClose, child: Text(t.closeSession)),
              if (!connecting)
                TextButton(
                  key: const ValueKey('reconnectNow'),
                  onPressed: onReconnect,
                  child: Text(reconnectIn == null ? t.reconnect : t.reconnectNow),
                ),
            ];
            if (!_details && buttons.length <= 3 && box.maxWidth >= 420 + 60 * buttons.length) {
              return Row(
                children: [
                  Expanded(child: status),
                  ...buttons,
                ],
              );
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                status,
                if (_details) ...[
                  const SizedBox(height: 10),
                  Divider(height: 1, color: c.line),
                  Flexible(child: ConnectionLogView(log: log)),
                ],
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: Wrap(alignment: WrapAlignment.end, children: buttons),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Future<void> _copyLog(AppLocalizations t) async {
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: connectionLogText(t, widget.session.connectionLog)));
    messenger.showSnackBar(SnackBar(content: Text(t.copied), duration: const Duration(seconds: 1)));
  }
}

class _StatusButton extends StatelessWidget {
  const _StatusButton({super.key, required this.name, required this.icon, required this.onPressed});

  final String name;
  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: name,
    child: InkWell(
      canRequestFocus: false,
      borderRadius: BorderRadius.circular(6),
      onTap: onPressed,
      child: SizedBox(
        width: 30,
        height: double.infinity,
        child: Icon(icon, size: 17, color: context.colors.muted),
      ),
    ),
  );
}

class _StatusLine extends StatefulWidget {
  const _StatusLine({
    required this.session,
    required this.appDirection,
    required this.height,
    required this.buttons,
    this.onUsage,
  });

  final TerminalSession session;

  final TextDirection appDirection;
  final double height;
  final List<Widget> buttons;
  final VoidCallback? onUsage;

  @override
  State<_StatusLine> createState() => _StatusLineState();
}

class _StatusLineState extends State<_StatusLine> {
  static const _roomForSize = 320.0;
  static const _roomForUsage = 520.0;

  late final Terminal _terminal = widget.session.terminal..addListener(_changed);

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _terminal.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final c = context.colors;
    final target = session.target;
    final local = target.protocol == ConnectionProtocol.local;
    final style = TextStyle(fontSize: 11.5, color: c.muted, height: 1.2);
    return Container(
      key: const ValueKey('terminalStatusLine'),
      height: widget.height,
      padding: const EdgeInsets.only(left: 12, right: 6),
      decoration: BoxDecoration(
        color: c.page,
        border: Border(top: BorderSide(color: c.line)),
      ),
      child: LayoutBuilder(
        builder: (context, box) => Row(
          children: [
            Container(
              width: 7,
              height: 7,
              margin: const EdgeInsetsDirectional.only(end: 8),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: switch (session.state) {
                  SessionState.connected => c.success,
                  SessionState.connecting => c.brandBright,
                  SessionState.closed => session.problem == null ? c.muted : c.danger,
                },
              ),
            ),
            Expanded(
              child: Text(
                [
                  target.label,
                  ?session.os?.title,
                  if (!local) ...[
                    switch (target.protocol) {
                      ConnectionProtocol.ssh => target.mosh ? 'Mosh' : 'SSH',
                      ConnectionProtocol.telnet => 'Telnet',
                      ConnectionProtocol.serial => 'Serial',
                      ConnectionProtocol.local => '',
                    },
                    (target.mosh ? TerminalCharset.utf8 : target.charset).label,
                    if (target.protocol != ConnectionProtocol.serial && !target.mosh) target.terminalType,
                  ],
                ].join('    '),
                textDirection: TextDirection.ltr,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: style,
              ),
            ),
            const SizedBox(width: 12),
            if (session.silence case final silence?) ...[
              Text(
                lastContactText(AppLocalizations.of(context), silence),
                key: const ValueKey('lastContact'),
                textDirection: widget.appDirection,
                style: style.copyWith(color: c.danger, fontWeight: FontWeight.w700),
              ),
              const SizedBox(width: 12),
            ],
            if (session.usage case final usage? when box.maxWidth >= _roomForUsage)
              UsageSummary(key: ObjectKey(usage), monitor: usage, style: style, onTap: widget.onUsage),
            if (box.maxWidth >= _roomForSize) ...[
              if (session.latency case final latency?)
                ValueListenableBuilder(
                  valueListenable: latency,
                  builder: (context, latency, _) => latency == null
                      ? const SizedBox.shrink()
                      : Padding(
                          padding: const EdgeInsets.only(right: 12),
                          child: Text(
                            AppLocalizations.of(context).latency(math.max(1, latency.inMilliseconds)),
                            key: const ValueKey('latency'),
                            textDirection: TextDirection.ltr,
                            style: style,
                          ),
                        ),
                ),
              Text(
                '${session.terminal.viewWidth} × ${session.terminal.viewHeight}',
                textDirection: TextDirection.ltr,
                style: style,
              ),
            ],
            const SizedBox(width: 6),
            ...widget.buttons,
          ],
        ),
      ),
    );
  }
}
