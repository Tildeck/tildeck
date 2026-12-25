import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class CustomTextEdit extends StatefulWidget {
  CustomTextEdit({
    super.key,
    required this.child,
    required this.onInsert,
    required this.onDelete,
    required this.onComposing,
    required this.onAction,
    required this.onKeyEvent,
    required this.focusNode,
    this.autofocus = false,
    this.readOnly = false,
    // this.initEditingState = TextEditingValue.empty,
    this.inputType = TextInputType.text,
    this.inputAction = TextInputAction.newline,
    this.keyboardAppearance = Brightness.light,
    this.deleteDetection = false,
  });

  final Widget child;

  final void Function(String) onInsert;

  final void Function() onDelete;

  final void Function(String?) onComposing;

  final void Function(TextInputAction) onAction;

  final KeyEventResult Function(FocusNode, KeyEvent) onKeyEvent;

  final FocusNode focusNode;

  final bool autofocus;

  final bool readOnly;

  final TextInputType inputType;

  final TextInputAction inputAction;

  final Brightness keyboardAppearance;

  final bool deleteDetection;

  @override
  CustomTextEditState createState() => CustomTextEditState();
}

typedef _HeldText = ({String keyboardText, String deliveredText, String text});

class CustomTextEditState extends State<CustomTextEdit>
    with TextInputClient, DeltaTextInputClient {
  TextInputConnection? _connection;

  @override
  void initState() {
    widget.focusNode.addListener(_onFocusChange);
    super.initState();
  }

  @override
  void didUpdateWidget(CustomTextEdit oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (widget.focusNode != oldWidget.focusNode) {
      oldWidget.focusNode.removeListener(_onFocusChange);
      widget.focusNode.addListener(_onFocusChange);
    }

    if (!_shouldCreateInputConnection) {
      _closeInputConnectionIfNeeded();
    } else {
      if (oldWidget.readOnly && widget.focusNode.hasFocus) {
        _openInputConnection();
      }
    }
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_onFocusChange);
    _closeInputConnectionIfNeeded();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      onKeyEvent: _onKeyEvent,
      child: widget.child,
    );
  }

  bool get hasInputConnection => _connection != null && _connection!.attached;

  void requestKeyboard() {
    if (widget.focusNode.hasFocus) {
      _openInputConnection();
    } else {
      widget.focusNode.requestFocus();
    }
  }

  void closeKeyboard() {
    endComposing();
    _closeInputConnectionIfNeeded();
  }

  void setEditingState(TextEditingValue value) {
    _currentEditingState = value;
    if (hasInputConnection) {
      _connection!.setEditingState(value);
    }
  }

  void setEditableRect(Rect rect, Rect caretRect) {
    if (!hasInputConnection) {
      return;
    }

    _connection?.setEditableSizeAndTransform(
      rect.size,
      Matrix4.translationValues(0, 0, 0),
    );

    _connection?.setCaretRect(caretRect);
  }

  void _onFocusChange() {
    _openOrCloseInputConnectionIfNeeded();
  }

  KeyEventResult _onKeyEvent(FocusNode focusNode, KeyEvent event) {
    if (_held != null) return KeyEventResult.skipRemainingHandlers;

    final result = widget.onKeyEvent(focusNode, event);
    if (event is KeyDownEvent && result == KeyEventResult.handled) {
      endComposing();
    }
    return result;
  }

  void _openOrCloseInputConnectionIfNeeded() {
    if (widget.focusNode.hasFocus && widget.focusNode.consumeKeyboardToken()) {
      _openInputConnection();
    } else if (!widget.focusNode.hasFocus) {
      endComposing();
      _closeInputConnectionIfNeeded();
    }
  }

  bool get _shouldCreateInputConnection => kIsWeb || !widget.readOnly;

  void _openInputConnection() {
    if (!_shouldCreateInputConnection) {
      return;
    }

    if (hasInputConnection) {
      _connection!.show();
    } else {
      final config = TextInputConfiguration(
        viewId: View.of(context).viewId,
        inputType: widget.inputType,
        inputAction: widget.inputAction,
        keyboardAppearance: widget.keyboardAppearance,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        enableDeltaModel: _isAndroid,
      );

      _connection = TextInput.attach(this, config);

      _connection!.show();

      // setEditableRect(Rect.zero, Rect.zero);

      _startOver();
    }
  }

  void _closeInputConnectionIfNeeded() {
    if (hasInputConnection) {
      _connection!.close();
    }
    _connection = null;
  }

  TextEditingValue get _initEditingState => widget.deleteDetection
      ? const TextEditingValue(
          text: '  ',
          selection: TextSelection.collapsed(offset: 2),
        )
      : const TextEditingValue(
          text: '',
          selection: TextSelection.collapsed(offset: 0),
        );

  late var _currentEditingState = _initEditingState.copyWith();

  _HeldText? _held;

  var _isDelivering = false;

  var _endsAfterDelivery = false;

  static const _longestTypedText = 256;

  static final _lineEnd = RegExp('[\r\n]');

  bool get _isAndroid => defaultTargetPlatform == TargetPlatform.android;

  static final _spelledCharacters = RegExp(
    '[\u1100-\u11ff\u3040-\u318f\u31a0-\u31bf\uac00-\ud7ff\uff66-\uff9f]',
  );

  bool _waitsForChoice(String composingText) =>
      !_isAndroid || _spelledCharacters.hasMatch(composingText);

  void endComposing() {
    if (_isDelivering) {
      _endsAfterDelivery = true;
      return;
    }
    if (_currentEditingState.text == _initEditingState.text) return;
    _releaseHeldText();
    _startOver();
  }

  void _releaseHeldText() {
    final held = _held;
    if (held == null) return;
    _held = null;
    widget.onComposing(null);
    if (_isAndroid) {
      widget.onInsert(held.text);
    }
  }

  bool get _isAtStart =>
      _currentEditingState.text == _initEditingState.text &&
      _currentEditingState.selection.isCollapsed &&
      _currentEditingState.selection.baseOffset ==
          _initEditingState.selection.baseOffset;

  bool get _needsFreshText {
    if (!_currentEditingState.composing.isCollapsed || _isAtStart) return false;
    if (!_isAndroid) return true;

    final text = _currentEditingState.text;
    return text.length < _initEditingState.text.length ||
        text.length > _longestTypedText ||
        text.contains(_lineEnd) ||
        _currentEditingState.selection.start != text.length;
  }

  void _startOver() {
    _held = null;
    setEditingState(_initEditingState);
  }

  void _deliver(String deliveredText, String text) {
    final before = deliveredText.runes.toList();
    final now = text.runes.toList();
    var same = 0;
    while (same < before.length &&
        same < now.length &&
        before[same] == now[same]) {
      same++;
    }
    _isDelivering = true;
    try {
      for (var i = same; i < before.length; i++) {
        widget.onDelete();
      }
      if (same < now.length) {
        widget.onInsert(String.fromCharCodes(now, same));
      }
    } finally {
      _isDelivering = false;
    }
  }

  @override
  TextEditingValue? get currentTextEditingValue {
    return _currentEditingState;
  }

  @override
  AutofillScope? get currentAutofillScope {
    return null;
  }

  @override
  void updateEditingValue(TextEditingValue value) {
    _update(_currentEditingState.text, value);
  }

  @override
  void updateEditingValueWithDeltas(List<TextEditingDelta> deltas) {
    if (deltas.isEmpty) {
      return updateEditingValue(
        _currentEditingState.copyWith(composing: TextRange.empty),
      );
    }
    _update(deltas.first.oldText, deltas.last.apply(TextEditingValue.empty));
  }

  void _update(String oldText, TextEditingValue value) {
    if (_held != null && _held!.keyboardText != oldText) {
      _releaseHeldText();
    }
    final deliveredText = _held?.deliveredText ?? oldText;

    _currentEditingState = value;

    final text = value.text;
    final composing = value.composing;
    final composingText =
        composing.isCollapsed ? null : composing.textInside(text);
    final marksDeliveredText = _held == null && text == oldText;
    final held = composingText != null &&
            !marksDeliveredText &&
            _waitsForChoice(composingText)
        ? (
            keyboardText: text,
            deliveredText: composing.textBefore(text) + composing.textAfter(text),
            text: composingText,
          )
        : null;
    _held = held;
    widget.onComposing(held?.text);

    _deliver(deliveredText, held?.deliveredText ?? text);

    if (_endsAfterDelivery) {
      _endsAfterDelivery = false;
      endComposing();
    } else if (_needsFreshText) {
      _startOver();
    }
  }

  @override
  void performAction(TextInputAction action) {
    // print('performAction $action');
    if (_isAndroid) {
      endComposing();
    }
    widget.onAction(action);
  }

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {
    // print('updateFloatingCursor $point');
  }

  @override
  void showAutocorrectionPromptRect(int start, int end) {
    // print('showAutocorrectionPromptRect');
  }

  @override
  void connectionClosed() {
    // print('connectionClosed');
  }

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {
    // print('performPrivateCommand $action');
  }

  @override
  void insertTextPlaceholder(Size size) {
    // print('insertTextPlaceholder');
  }

  @override
  void removeTextPlaceholder() {
    // print('removeTextPlaceholder');
  }

  @override
  void showToolbar() {
    // print('showToolbar');
  }
}
