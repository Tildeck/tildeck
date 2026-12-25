import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class AndroidKeyboard {
  AndroidKeyboard(this._tester);

  final WidgetTester _tester;

  bool resetsArriveLate = false;
  bool endsWithReplacement = false;
  int _resetsSeen = 0;

  int get resets => _calls('TextInput.setEditingState').length;

  int get _client => (_calls('TextInput.setClient').last.arguments as List).first as int;

  List<MethodCall> _calls(String method) => _tester.testTextInput.log.where((call) => call.method == method).toList();

  String text = '';
  TextRange _composing = TextRange.empty;
  TextSelection _selection = const TextSelection.collapsed(offset: 0);

  void takeResets() {
    final resets = _calls('TextInput.setEditingState');
    if (resets.length == _resetsSeen) return;
    _resetsSeen = resets.length;
    final state = TextEditingValue.fromJSON((resets.last.arguments as Map).cast<String, dynamic>());
    text = state.text;
    _composing = state.composing;
    _selection = state.selection;
  }

  Future<void> compose(String word) => _replaceWord(word, composing: true);

  Future<void> commit(String word) => _replaceWord(word, composing: false);

  Future<void> _replaceWord(String word, {required bool composing}) {
    final replaced = _composing.isValid ? _composing : TextRange.collapsed(text.length);
    return _edit(replaced, word, composing: composing);
  }

  Future<void> erase() => _edit(TextRange(start: text.length - 1, end: text.length), '', composing: false);

  Future<void> finishComposing() {
    _composing = TextRange.empty;
    return _send([]);
  }

  Future<void> composeAgain(int start) {
    _composing = TextRange(start: start, end: text.length);
    return _send([_delta(text, const TextRange(start: -1, end: -1), '')]);
  }

  Future<void> moveCursor(int offset) {
    _selection = TextSelection.collapsed(offset: offset);
    return _send([_delta(text, const TextRange(start: -1, end: -1), '')]);
  }

  Future<void> commitAndCompose(String committed, String composed) {
    final first = _replace(_composing, committed, composing: false);
    return _send([first, _replace(TextRange.collapsed(text.length), composed, composing: true)]);
  }

  Future<void> _edit(TextRange range, String replacement, {required bool composing}) {
    final replaced = _replace(range, replacement, composing: composing);
    return _send([replaced, if (!endsWithReplacement) _delta(text, const TextRange(start: -1, end: -1), '')]);
  }

  Map<String, Object> _replace(TextRange range, String replacement, {required bool composing}) {
    final oldText = text;
    text = text.replaceRange(range.start, range.end, replacement);
    final end = range.start + replacement.length;
    _selection = TextSelection.collapsed(offset: end);
    _composing = composing ? TextRange(start: range.start, end: end) : TextRange.empty;
    return _delta(oldText, range, replacement);
  }

  Map<String, Object> _delta(String oldText, TextRange range, String replacement) => {
    'oldText': oldText,
    'deltaText': replacement,
    'deltaStart': range.start,
    'deltaEnd': range.end,
    'selectionBase': _selection.baseOffset,
    'selectionExtent': _selection.extentOffset,
    'selectionAffinity': 'TextAffinity.downstream',
    'selectionIsDirectional': false,
    'composingBase': _composing.start,
    'composingExtent': _composing.end,
  };

  Future<void> _send(List<Map<String, Object>> deltas) async {
    await _deliver(deltas);
    await _tester.pump();
    if (!resetsArriveLate) takeResets();
  }

  Future<void> _deliver(List<Map<String, Object>> deltas) async {
    await _tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/textinput',
      const JSONMethodCodec().encodeMethodCall(
        MethodCall('TextInputClient.updateEditingStateWithDeltas', [
          _client,
          {'deltas': deltas},
        ]),
      ),
      (_) {},
    );
  }
}

Future<void> typeWithKeyboard(WidgetTester tester, String text) {
  final keyboard = AndroidKeyboard(tester)..takeResets();
  return keyboard._deliver([keyboard._replace(TextRange.collapsed(keyboard.text.length), text, composing: false)]);
}
