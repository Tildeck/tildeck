import 'dart:async';
import 'dart:math' show max, min;

import 'package:xterm/src/base/observable.dart';
import 'package:xterm/src/core/buffer/buffer.dart';
import 'package:xterm/src/core/buffer/cell_offset.dart';
import 'package:xterm/src/core/buffer/line.dart';
import 'package:xterm/src/core/cell.dart';
import 'package:xterm/src/core/cursor.dart';
import 'package:xterm/src/core/escape/emitter.dart';
import 'package:xterm/src/core/escape/handler.dart';
import 'package:xterm/src/core/escape/parser.dart';
import 'package:xterm/src/core/input/enhanced_keys.dart';
import 'package:xterm/src/core/input/handler.dart';
import 'package:xterm/src/core/input/keyboard_flags.dart';
import 'package:xterm/src/core/input/keys.dart';
import 'package:xterm/src/core/mouse/button.dart';
import 'package:xterm/src/core/mouse/button_state.dart';
import 'package:xterm/src/core/mouse/handler.dart';
import 'package:xterm/src/core/mouse/mode.dart';
import 'package:xterm/src/core/platform.dart';
import 'package:xterm/src/core/program_colors.dart';
import 'package:xterm/src/core/state.dart';
import 'package:xterm/src/core/tabs.dart';
import 'package:xterm/src/ui/cursor_type.dart';
import 'package:xterm/src/utils/ascii.dart';
import 'package:xterm/src/utils/circular_buffer.dart';
import 'package:xterm/src/utils/unicode_v11.dart';

/// [Terminal] is an interface to interact with command line applications. It
/// translates escape sequences from the application into updates to the
/// [buffer] and events such as [onTitleChange] or [onBell], as well as
/// translating user input into escape sequences that the application can
/// understand.
class Terminal with Observable implements TerminalState, EscapeHandler {
  /// The number of lines that the scrollback buffer can hold. If the buffer
  /// exceeds this size, the lines at the top of the buffer will be removed.
  final int maxLines;

  /// Function that is called when the program requests the terminal to ring
  /// the bell. If not set, the terminal will do nothing.
  void Function()? onBell;

  /// Function that is called when the program requests the terminal to change
  /// the title of the window to [title].
  void Function(String title)? onTitleChange;

  /// Function that is called when the program requests the terminal to change
  /// the icon of the window. [icon] is the name of the icon.
  void Function(String icon)? onIconChange;

  /// Function that is called when the terminal emits data to the underlying
  /// program. This is typically caused by user inputs from [textInput],
  /// [keyInput], [mouseInput], or [paste].
  void Function(String data)? onOutput;

  /// Function that is called when the dimensions of the terminal change.
  void Function(int width, int height, int pixelWidth, int pixelHeight)?
      onResize;

  /// The [TerminalInputHandler] used by this terminal. [defaultInputHandler] is
  /// used when not specified. User of this class can provide their own
  /// implementation of [TerminalInputHandler] or extend [defaultInputHandler]
  /// with [CascadeInputHandler].
  TerminalInputHandler? inputHandler;

  TerminalMouseHandler? mouseHandler;

  /// The callback that is called when the terminal receives a unrecognized
  /// escape sequence.
  void Function(String code, List<String> args)? onPrivateOSC;

  void Function(String address)? onFolderChange;

  /// The addresses programs linked their output to (OSC 8), each once. Cells
  /// refer to them by position; 0 is no link.
  final List<String> _links;

  final Map<String, int> _linkPositions;

  static const _maxLinks = 0xffff;

  final List<int> underlineColors;

  static const _maxUnderlineColors =
      CellAttr.underlineColorMask >> CellAttr.underlineColorShift;

  /// The address the program linked the cell at [position] to, if any.
  String? linkAt(CellOffset position) {
    if (position.y < 0 || position.y >= lines.length) return null;
    final line = lines[position.y];
    if (position.x < 0 || position.x >= line.length) return null;
    final link = line.getLink(position.x);
    return link == 0 ? null : _links[link];
  }

  void _setLink(String address) {
    if (address.isEmpty) {
      _cursorStyle.link = 0;
      return;
    }
    var position = _linkPositions[address];
    if (position == null && _links.length <= _maxLinks) {
      position = _linkPositions[address] = _links.length;
      _links.add(address);
    }
    _cursorStyle.link = position ?? 0;
  }

  /// Clears the screen and the scrollback, keeping the cursor's line at the
  /// top. A full-screen program keeps its screen.
  void clearAll() {
    if (isUsingAltBuffer) {
      _mainBuffer.clearScrollback();
    } else {
      _mainBuffer.clearAroundCursor();
    }
    notifyListeners();
  }

  /// Flag to toggle os specific behaviors.
  final TerminalTargetPlatform platform;

  /// Characters that break selection when double clicking. If not set, the
  /// [Buffer.defaultWordSeparators] will be used.
  final Set<int>? wordSeparators;

  Terminal({
    this.maxLines = 1000,
    this.onBell,
    this.onTitleChange,
    this.onIconChange,
    this.onOutput,
    this.onResize,
    this.platform = TerminalTargetPlatform.unknown,
    this.inputHandler = defaultInputHandler,
    this.mouseHandler = defaultMouseHandler,
    this.onPrivateOSC,
    this.reflowEnabled = true,
    this.wordSeparators,
    Terminal? linksOf,
  })  : _links = linksOf?._links ?? [''],
        _linkPositions = linksOf?._linkPositions ?? {},
        underlineColors = linksOf?.underlineColors ?? [0];

  late final _parser = EscapeParser(this);

  final _emitter = const EscapeEmitter();

  late var _buffer = _mainBuffer;

  late final _mainBuffer = Buffer(
    this,
    maxLines: maxLines,
    isAltBuffer: false,
    wordSeparators: wordSeparators,
  );

  late final _altBuffer = Buffer(
    this,
    maxLines: maxLines,
    isAltBuffer: true,
    wordSeparators: wordSeparators,
  );

  final _tabStops = TabStops();

  /// The last character written to the buffer. Used to implement some escape
  /// sequences that repeat the last character.
  var _precedingCodepoint = 0;

  /* TerminalState */

  int _viewWidth = 80;

  int _viewHeight = 24;

  final _cursorStyle = CursorStyle();

  bool _insertMode = false;

  bool _lineFeedMode = false;

  bool _cursorKeysMode = false;

  bool _reverseDisplayMode = false;

  bool _originMode = false;

  bool _autoWrapMode = true;

  MouseMode _mouseMode = MouseMode.none;

  MouseReportMode _mouseReportMode = MouseReportMode.normal;

  bool _cursorBlinkMode = false;

  bool _cursorVisibleMode = true;

  TerminalCursorType? _cursorShape;

  bool _cursorShapeBlinks = false;

  bool _appKeypadMode = false;

  bool _reportFocusMode = false;

  bool _altBufferMouseScrollMode = false;

  bool _bracketedPasteMode = false;

  bool _synchronizedOutput = false;

  Timer? _heldUpdate;

  final _mainKeyboardFlags = KeyboardFlags();

  final _altKeyboardFlags = KeyboardFlags();

  int _modifyOtherKeys = 0;

  String _title = '';

  final _titles = <String>[];

  static const _maxTitles = 10;

  ProgramColors _colors = const {};

  /* State getters */

  /// Number of cells in a terminal row.
  @override
  int get viewWidth => _viewWidth;

  /// Number of rows in this terminal.
  @override
  int get viewHeight => _viewHeight;

  @override
  CursorStyle get cursor => _cursorStyle;

  @override
  bool get insertMode => _insertMode;

  @override
  bool get lineFeedMode => _lineFeedMode;

  @override
  bool get cursorKeysMode => _cursorKeysMode;

  @override
  bool get reverseDisplayMode => _reverseDisplayMode;

  @override
  bool get originMode => _originMode;

  @override
  bool get autoWrapMode => _autoWrapMode;

  @override
  MouseMode get mouseMode => _mouseMode;

  @override
  MouseReportMode get mouseReportMode => _mouseReportMode;

  @override
  bool get cursorBlinkMode => _cursorBlinkMode;

  @override
  bool get cursorVisibleMode => _cursorVisibleMode;

  TerminalCursorType? get cursorShapeOfProgram => _cursorShape;

  bool get cursorBlinks => _cursorBlinkMode || _cursorShapeBlinks;

  @override
  bool get appKeypadMode => _appKeypadMode;

  @override
  bool get reportFocusMode => _reportFocusMode;

  @override
  bool get altBufferMouseScrollMode => _altBufferMouseScrollMode;

  @override
  bool get bracketedPasteMode => _bracketedPasteMode;

  KeyboardFlags get _keyboardFlags =>
      isUsingAltBuffer ? _altKeyboardFlags : _mainKeyboardFlags;

  @override
  int get keyboardFlags => _keyboardFlags.current;

  @override
  int get modifyOtherKeys => _modifyOtherKeys;

  bool get reportsKeyRelease =>
      keyboardFlags & EnhancedKeysHandler.reportsEvents != 0;

  ProgramColors get colors => _colors;

  /// Current active buffer of the terminal. This is initially [mainBuffer] and
  /// can be switched back and forth from [altBuffer] to [mainBuffer] when
  /// the underlying program requests it.
  Buffer get buffer => _buffer;

  Buffer get mainBuffer => _mainBuffer;

  Buffer get altBuffer => _altBuffer;

  bool get isUsingAltBuffer => _buffer == _altBuffer;

  /// Lines of the active buffer.
  IndexAwareCircularBuffer<BufferLine> get lines => _buffer.lines;

  /// Whether the terminal performs reflow when the viewport size changes or
  /// simply truncates lines. true by default.
  @override
  bool reflowEnabled;

  /// Writes the data from the underlying program to the terminal. Calling this
  /// updates the states of the terminal and emits events such as [onBell] or
  /// [onTitleChange] when the escape sequences in [data] request it.
  void write(String data) {
    _parser.write(data);
    if (_synchronizedOutput) {
      _heldUpdate ??= Timer(_longestHold, _showUpdate);
    } else {
      _showUpdate();
    }
  }

  static const _longestHold = Duration(milliseconds: 150);

  void _showUpdate() {
    _heldUpdate?.cancel();
    _heldUpdate = null;
    notifyListeners();
  }

  /// Sends a key event to the underlying program.
  ///
  /// See also:
  /// - [charInput]
  /// - [textInput]
  /// - [paste]
  bool keyInput(
    TerminalKey key, {
    bool shift = false,
    bool alt = false,
    bool ctrl = false,
    TerminalKeyAction action = TerminalKeyAction.press,
  }) {
    final output =
        keyOutput(key, shift: shift, alt: alt, ctrl: ctrl, action: action);

    if (output != null) {
      onOutput?.call(output);
      return true;
    }

    return false;
  }

  String? keyOutput(
    TerminalKey key, {
    bool shift = false,
    bool alt = false,
    bool ctrl = false,
    TerminalKeyAction action = TerminalKeyAction.press,
  }) {
    final event = TerminalKeyboardEvent(
      key: key,
      shift: shift,
      alt: alt,
      ctrl: ctrl,
      state: this,
      altBuffer: isUsingAltBuffer,
      platform: platform,
      action: action,
    );
    if (action != TerminalKeyAction.release) return inputHandler?.call(event);
    return reportsKeyRelease ? const EnhancedKeysHandler()(event) : null;
  }

  /// Similary to [keyInput], but takes a character as input instead of a
  /// [TerminalKey].
  ///
  /// See also:
  /// - [keyInput]
  /// - [textInput]
  /// - [paste]
  bool charInput(
    int charCode, {
    bool alt = false,
    bool ctrl = false,
  }) {
    if (ctrl) {
      // a(97) ~ z(122)
      if (charCode >= Ascii.a && charCode <= Ascii.z) {
        final output = charCode - Ascii.a + 1;
        onOutput?.call(String.fromCharCode(output));
        return true;
      }

      // [(91) ~ _(95)
      if (charCode >= Ascii.openBracket && charCode <= Ascii.underscore) {
        final output = charCode - Ascii.openBracket + 27;
        onOutput?.call(String.fromCharCode(output));
        return true;
      }
    }

    if (alt && platform != TerminalTargetPlatform.macos) {
      if (charCode >= Ascii.a && charCode <= Ascii.z) {
        final code = charCode - Ascii.a + 65;
        final input = [0x1b, code];
        onOutput?.call(String.fromCharCodes(input));
        return true;
      }
    }

    return false;
  }

  /// Sends regular text input to the underlying program.
  ///
  /// See also:
  /// - [keyInput]
  /// - [charInput]
  /// - [paste]
  void textInput(String text) {
    onOutput?.call(text);
  }

  /// Similar to [textInput], except that when the program tells the terminal
  /// that it supports [bracketedPasteMode], the text is wrapped in escape
  /// sequences to indicate that it is a paste operation. Prefer this method
  /// over [textInput] when pasting text.
  ///
  /// See also:
  /// - [textInput]
  void paste(String text) {
    final pasted = _emitter.pasted(text);
    if (_bracketedPasteMode) {
      onOutput?.call(_emitter.bracketedPaste(pasted));
    } else {
      textInput(pasted);
    }
  }

  void focusInput(bool focused) {
    if (_reportFocusMode) onOutput?.call(_emitter.focus(focused));
  }

  // Handle a mouse event and return true if it was handled.
  bool mouseInput(
    TerminalMouseButton button,
    TerminalMouseButtonState buttonState,
    CellOffset position, {
    bool motion = false,
    int modifiers = 0,
  }) {
    final output = mouseHandler?.call(TerminalMouseEvent(
      button: button,
      buttonState: buttonState,
      position: position,
      state: this,
      platform: platform,
      motion: motion,
      modifiers: modifiers,
    ));
    if (output != null) {
      onOutput?.call(output);
      return true;
    }
    return false;
  }

  /// Resize the terminal screen. [newWidth] and [newHeight] should be greater
  /// than 0. Text reflow is currently not implemented and will be avaliable in
  /// the future.
  @override
  void resize(
    int newWidth,
    int newHeight, [
    int? pixelWidth,
    int? pixelHeight,
  ]) {
    newWidth = max(newWidth, 1);
    newHeight = max(newHeight, 1);

    //we need to resize both buffers so that they are ready when we switch between them
    _altBuffer.resize(_viewWidth, _viewHeight, newWidth, newHeight);
    _mainBuffer.resize(_viewWidth, _viewHeight, newWidth, newHeight);

    _viewWidth = newWidth;
    _viewHeight = newHeight;

    if (buffer == _altBuffer) {
      buffer.clearScrollback();
    }

    _altBuffer.resetVerticalMargins();
    _mainBuffer.resetVerticalMargins();

    onResize?.call(newWidth, newHeight, pixelWidth ?? 0, pixelHeight ?? 0);
  }

  @override
  String toString() {
    return 'Terminal(#$hashCode, $_viewWidth x $_viewHeight, ${_buffer.height} lines)';
  }

  /* Handlers */

  @override
  void writeChar(int char) {
    _precedingCodepoint = char;
    _buffer.writeChar(char);
  }

  /* SBC */

  @override
  void bell() {
    onBell?.call();
  }

  @override
  void backspaceReturn() {
    _buffer.moveCursorX(-1);
  }

  @override
  void tab() {
    final nextStop = _tabStops.find(_buffer.cursorX + 1, _viewWidth);

    if (nextStop != null) {
      _buffer.setCursorX(nextStop);
    } else {
      _buffer.setCursorX(_viewWidth);
      _buffer.cursorGoForward(); // Enter pending-wrap state
    }
  }

  @override
  void lineFeed() {
    _buffer.lineFeed();
  }

  @override
  void carriageReturn() {
    _buffer.setCursorX(0);
  }

  @override
  void shiftOut() {
    _buffer.charset.use(1);
  }

  @override
  void shiftIn() {
    _buffer.charset.use(0);
  }

  @override
  void unknownSBC(int char) {
    // no-op
  }

  /* ANSI sequence */

  @override
  void saveCursor() {
    _buffer.saveCursor();
  }

  @override
  void restoreCursor() {
    _buffer.restoreCursor();
  }

  @override
  void index() {
    _buffer.index();
  }

  @override
  void nextLine() {
    _buffer.index();
    _buffer.setCursorX(0);
  }

  @override
  void setTapStop() {
    _tabStops.setAt(_buffer.cursorX);
  }

  @override
  void reverseIndex() {
    _buffer.reverseIndex();
  }

  @override
  void designateCharset(int charset, int name) {
    _buffer.charset.designate(charset, name);
  }

  @override
  void reset() {
    _cursorStyle.reset();
    _cursorStyle.link = 0;
    _mainBuffer.reset();
    _altBuffer.reset();
    _buffer = _mainBuffer;
    _tabStops.reset();
    _precedingCodepoint = 0;
    _insertMode = false;
    _lineFeedMode = false;
    _cursorKeysMode = false;
    _reverseDisplayMode = false;
    _originMode = false;
    _autoWrapMode = true;
    _mouseMode = MouseMode.none;
    _mouseReportMode = MouseReportMode.normal;
    _cursorBlinkMode = false;
    _cursorVisibleMode = true;
    _cursorShape = null;
    _cursorShapeBlinks = false;
    _appKeypadMode = false;
    _reportFocusMode = false;
    _altBufferMouseScrollMode = false;
    _bracketedPasteMode = false;
    _synchronizedOutput = false;
    _mainKeyboardFlags.clear();
    _altKeyboardFlags.clear();
    _modifyOtherKeys = 0;
    _titles.clear();
    _colors = const {};
  }

  @override
  void unkownEscape(int char) {
    // no-op
  }

  /* CSI */

  @override
  void repeatPreviousCharacter(int count) {
    if (_precedingCodepoint == 0) {
      return;
    }

    final screen = viewWidth * viewHeight;
    final charactersInRow = max(1, viewWidth ~/ max(1, unicodeV11.wcwidth(_precedingCodepoint)));
    final written = count <= screen ? count : screen + (count - screen) % charactersInRow;
    for (var i = 0; i < written; i++) {
      _buffer.writeChar(_precedingCodepoint);
    }
  }

  @override
  void setCursor(int x, int y) {
    _buffer.setCursor(x, y);
  }

  @override
  void setCursorX(int x) {
    _buffer.setCursorX(x);
  }

  @override
  void setCursorY(int y) {
    _buffer.setCursorY(y);
  }

  @override
  void moveCursorX(int offset) {
    _buffer.moveCursorX(offset);
  }

  @override
  void moveCursorY(int n) {
    _buffer.moveCursorY(n);
  }

  @override
  void clearTabStopUnderCursor() {
    _tabStops.clearAt(_buffer.cursorX);
  }

  @override
  void clearAllTabStops() {
    _tabStops.clearAll();
  }

  @override
  void sendPrimaryDeviceAttributes() {
    onOutput?.call(_emitter.primaryDeviceAttributes());
  }

  @override
  void sendSecondaryDeviceAttributes() {
    onOutput?.call(_emitter.secondaryDeviceAttributes());
  }

  @override
  void sendTertiaryDeviceAttributes() {
    onOutput?.call(_emitter.tertiaryDeviceAttributes());
  }

  @override
  void sendOperatingStatus() {
    onOutput?.call(_emitter.operatingStatus());
  }

  @override
  void sendCursorPosition() {
    // Reported 1-based, as VT100 and xterm do (Tildeck patch 2).
    onOutput?.call(_emitter.cursorPosition(_buffer.cursorX + 1, _buffer.cursorY + 1));
  }

  @override
  void setMargins(int top, [int? bottom]) {
    _buffer.setVerticalMargins(top, bottom ?? viewHeight - 1);
  }

  @override
  void cursorNextLine(int amount) {
    _buffer.moveCursorY(amount);
    _buffer.setCursorX(0);
  }

  @override
  void cursorPrecedingLine(int amount) {
    _buffer.moveCursorY(-amount);
    _buffer.setCursorX(0);
  }

  @override
  void eraseDisplayBelow() {
    _buffer.eraseDisplayFromCursor();
  }

  @override
  void eraseDisplayAbove() {
    _buffer.eraseDisplayToCursor();
  }

  @override
  void eraseDisplay() {
    _buffer.eraseDisplay();
  }

  @override
  void eraseScrollbackOnly() {
    _buffer.clearScrollback();
  }

  @override
  void eraseLineRight() {
    _buffer.eraseLineFromCursor();
  }

  @override
  void eraseLineLeft() {
    _buffer.eraseLineToCursor();
  }

  @override
  void eraseLine() {
    _buffer.eraseLine();
  }

  @override
  void insertLines(int amount) {
    _buffer.insertLines(amount);
  }

  @override
  void deleteLines(int amount) {
    _buffer.deleteLines(amount);
  }

  @override
  void deleteChars(int amount) {
    _buffer.deleteChars(amount);
  }

  @override
  void scrollUp(int amount) {
    _buffer.scrollUp(amount);
  }

  @override
  void scrollDown(int amount) {
    _buffer.scrollDown(amount);
  }

  @override
  void eraseChars(int amount) {
    _buffer.eraseChars(amount);
  }

  @override
  void insertBlankChars(int amount) {
    _buffer.insertBlankChars(amount);
  }

  @override
  void sendSize() {
    onOutput?.call(_emitter.size(viewHeight, viewWidth));
  }

  @override
  void moveByTabs(int count) {
    var x = _buffer.cursorX;
    for (var i = min(count.abs(), _viewWidth); i > 0; i--) {
      x = count < 0
          ? _tabStops.findBefore(x) ?? 0
          : _tabStops.find(x + 1, _viewWidth) ?? _viewWidth - 1;
    }
    _buffer.setCursorX(x);
  }

  @override
  void sendModeState(int mode, {required bool isDec}) {
    final enabled = isDec ? _decModeState(mode) : _modeState(mode);
    onOutput?.call(_emitter.modeState(mode, enabled, isDec: isDec));
  }

  bool? _modeState(int mode) => switch (mode) {
        4 => _insertMode,
        20 => _lineFeedMode,
        _ => null,
      };

  bool? _decModeState(int mode) => switch (mode) {
        1 => _cursorKeysMode,
        5 => _reverseDisplayMode,
        6 => _originMode,
        7 => _autoWrapMode,
        9 => _mouseMode == MouseMode.clickOnly,
        12 => _cursorBlinkMode,
        25 => _cursorVisibleMode,
        47 || 1047 || 1049 => isUsingAltBuffer,
        1000 => _mouseMode == MouseMode.upDownScroll,
        1002 => _mouseMode == MouseMode.upDownScrollDrag,
        1003 => _mouseMode == MouseMode.upDownScrollMove,
        1004 => _reportFocusMode,
        1005 => _mouseReportMode == MouseReportMode.utf,
        1006 => _mouseReportMode == MouseReportMode.sgr,
        1007 => _altBufferMouseScrollMode,
        1015 => _mouseReportMode == MouseReportMode.urxvt,
        2004 => _bracketedPasteMode,
        2026 => _synchronizedOutput,
        _ => null,
      };

  @override
  void sendKeyboardFlags() {
    onOutput?.call(_emitter.keyboardFlags(keyboardFlags));
  }

  @override
  void setKeyboardFlags(int flags, int mode) {
    final asked = flags & EnhancedKeysHandler.supportedFlags;
    _keyboardFlags.set(switch (mode) {
      2 => keyboardFlags | asked,
      3 => keyboardFlags & ~asked,
      _ => asked,
    });
  }

  @override
  void pushKeyboardFlags(int flags) {
    _keyboardFlags.push(flags & EnhancedKeysHandler.supportedFlags);
  }

  @override
  void popKeyboardFlags(int count) {
    _keyboardFlags.pop(count);
  }

  @override
  void sendModifyOtherKeys() {
    onOutput?.call(_emitter.modifyOtherKeys(_modifyOtherKeys));
  }

  @override
  void setModifyOtherKeys(int level) {
    _modifyOtherKeys = level;
  }

  @override
  void pushTitle() {
    if (_titles.length == _maxTitles) _titles.removeAt(0);
    _titles.add(_title);
  }

  @override
  void popTitle() {
    if (_titles.isNotEmpty) setTitle(_titles.removeLast());
  }

  @override
  void setSynchronizedOutput(bool enabled) {
    _synchronizedOutput = enabled;
  }

  @override
  void unknownCSI(int finalByte) {
    // no-op
  }

  /* Modes */

  @override
  void setInsertMode(bool enabled) {
    _insertMode = enabled;
  }

  @override
  void setLineFeedMode(bool enabled) {
    _lineFeedMode = enabled;
  }

  @override
  void setUnknownMode(int mode, bool enabled) {
    // no-op
  }

  /* DEC Private modes */

  @override
  void setCursorKeysMode(bool enabled) {
    _cursorKeysMode = enabled;
  }

  @override
  void setReverseDisplayMode(bool enabled) {
    _reverseDisplayMode = enabled;
  }

  @override
  void setOriginMode(bool enabled) {
    _originMode = enabled;
  }

  @override
  void setColumnMode(bool enabled) {
    // no-op
  }

  @override
  void setAutoWrapMode(bool enabled) {
    _autoWrapMode = enabled;
  }

  @override
  void setMouseMode(MouseMode mode) {
    _mouseMode = mode;
  }

  @override
  void setCursorBlinkMode(bool enabled) {
    _cursorBlinkMode = enabled;
  }

  @override
  void setCursorVisibleMode(bool enabled) {
    _cursorVisibleMode = enabled;
  }

  @override
  void setCursorShape(TerminalCursorType? shape, {required bool blinks}) {
    _cursorShape = shape;
    _cursorShapeBlinks = blinks;
  }

  @override
  void useAltBuffer() {
    _buffer = _altBuffer;
  }

  @override
  void useMainBuffer() {
    _buffer = _mainBuffer;
  }

  @override
  void clearAltBuffer() {
    _altBuffer.clear();
    _altKeyboardFlags.clear();
  }

  @override
  void setAppKeypadMode(bool enabled) {
    _appKeypadMode = enabled;
  }

  @override
  void setReportFocusMode(bool enabled) {
    _reportFocusMode = enabled;
  }

  @override
  void setMouseReportMode(MouseReportMode mode) {
    _mouseReportMode = mode;
  }

  @override
  void setAltBufferMouseScrollMode(bool enabled) {
    _altBufferMouseScrollMode = enabled;
  }

  @override
  void setBracketedPasteMode(bool enabled) {
    _bracketedPasteMode = enabled;
  }

  @override
  void setUnknownDecMode(int mode, bool enabled) {
    // no-op
  }

  /* Select Graphic Rendition (SGR) */

  @override
  void resetCursorStyle() {
    _cursorStyle.reset();
  }

  @override
  void setCursorBold() {
    _cursorStyle.setBold();
  }

  @override
  void setCursorFaint() {
    _cursorStyle.setFaint();
  }

  @override
  void setCursorItalic() {
    _cursorStyle.setItalic();
  }

  @override
  void setCursorUnderline([UnderlineStyle style = UnderlineStyle.single]) {
    _cursorStyle.setUnderline(style);
  }

  @override
  void setUnderlineColor(int cellColor) {
    var position = underlineColors.indexOf(cellColor);
    if (position < 0 && underlineColors.length <= _maxUnderlineColors) {
      position = underlineColors.length;
      underlineColors.add(cellColor);
    }
    _cursorStyle.underlineColor = max(position, 0);
  }

  @override
  void resetUnderlineColor() {
    _cursorStyle.underlineColor = 0;
  }

  @override
  void setCursorBlink() {
    _cursorStyle.setBlink();
  }

  @override
  void setCursorInverse() {
    _cursorStyle.setInverse();
  }

  @override
  void setCursorInvisible() {
    _cursorStyle.setInvisible();
  }

  @override
  void setCursorStrikethrough() {
    _cursorStyle.setStrikethrough();
  }

  @override
  void unsetCursorBold() {
    _cursorStyle.unsetBold();
  }

  @override
  void unsetCursorFaint() {
    _cursorStyle.unsetFaint();
  }

  @override
  void unsetCursorItalic() {
    _cursorStyle.unsetItalic();
  }

  @override
  void unsetCursorUnderline() {
    _cursorStyle.unsetUnderline();
  }

  @override
  void unsetCursorBlink() {
    _cursorStyle.unsetBlink();
  }

  @override
  void unsetCursorInverse() {
    _cursorStyle.unsetInverse();
  }

  @override
  void unsetCursorInvisible() {
    _cursorStyle.unsetInvisible();
  }

  @override
  void unsetCursorStrikethrough() {
    _cursorStyle.unsetStrikethrough();
  }

  @override
  void setForegroundColor16(int color) {
    _cursorStyle.setForegroundColor16(color);
  }

  @override
  void setForegroundColor256(int index) {
    _cursorStyle.setForegroundColor256(index);
  }

  @override
  void setForegroundColorRgb(int r, int g, int b) {
    _cursorStyle.setForegroundColorRgb(r, g, b);
  }

  @override
  void resetForeground() {
    _cursorStyle.resetForegroundColor();
  }

  @override
  void setBackgroundColor16(int color) {
    _cursorStyle.setBackgroundColor16(color);
  }

  @override
  void setBackgroundColor256(int index) {
    _cursorStyle.setBackgroundColor256(index);
  }

  @override
  void setBackgroundColorRgb(int r, int g, int b) {
    _cursorStyle.setBackgroundColorRgb(r, g, b);
  }

  @override
  void resetBackground() {
    _cursorStyle.resetBackgroundColor();
  }

  @override
  void unsupportedStyle(int param) {
    // no-op
  }

  /* OSC */

  @override
  void setTitle(String name) {
    _title = name;
    onTitleChange?.call(name);
  }

  @override
  void setIconName(String name) {
    onIconChange?.call(name);
  }

  @override
  void unknownOSC(String ps, List<String> pt) {
    if (ps == '8' && pt.length >= 2) {
      _setLink(pt.sublist(1).join(';'));
      return;
    }
    if (ps == '7') {
      onFolderChange?.call(pt.join(';'));
      return;
    }
    if (!_changeColors(ps, pt)) onPrivateOSC?.call(ps, pt);
  }

  static const _dynamicColors = {
    '10': programForeground,
    '11': programBackground,
    '12': programCursor,
  };

  bool _changeColors(String ps, List<String> pt) {
    if (ps == '4') {
      for (var i = 0; i + 1 < pt.length; i += 2) {
        final index = int.tryParse(pt[i]);
        if (index == null || index < 0 || index > 255) continue;
        _changeColor(index, pt[i + 1], '4', [pt[i]]);
      }
      return true;
    }
    if (_dynamicColors[ps] case final first?) {
      for (var i = 0; i < pt.length && first + i <= programCursor; i++) {
        _changeColor(first + i, pt[i], '${10 + first + i - programForeground}');
      }
      return true;
    }
    if (ps == '104') {
      final all = pt.isEmpty || pt.first.isEmpty;
      final indexes = {for (final index in pt) int.tryParse(index)};
      _forgetColors((color) =>
          color < programForeground && (all || indexes.contains(color)));
      return true;
    }
    if (ps.length == 3 && ps.startsWith('1')) {
      if (_dynamicColors[ps.substring(1)] case final color?) {
        _forgetColors((changed) => changed == color);
        return true;
      }
    }
    return false;
  }

  void _changeColor(int color, String spec, String code,
      [List<String> index = const []]) {
    if (spec == '?') {
      final known = _colors[color];
      if (known == null) return onPrivateOSC?.call(code, [...index, spec]);
      onOutput?.call(_emitter.color([code, ...index].join(';'), known));
    } else if (parseProgramColor(spec) case final parsed?) {
      _colors = {..._colors, color: parsed};
    }
  }

  void _forgetColors(bool Function(int color) forgets) {
    if (!_colors.keys.any(forgets)) return;
    _colors = {
      for (final entry in _colors.entries)
        if (!forgets(entry.key)) entry.key: entry.value,
    };
  }
}
