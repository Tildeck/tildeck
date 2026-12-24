abstract class CellClusters {
  static const _afterLastCodePoint = 0x110000;
  static const _capacity = 1 << 16;
  static const _longest = 16;

  static final _texts = <String>[];
  static final _numbers = <String, int>{};

  static String textOf(int character) => character < _afterLastCodePoint
      ? String.fromCharCode(character)
      : _texts[character - _afterLastCodePoint];

  static int join(int character, int mark) {
    final text = textOf(character) + String.fromCharCode(mark);
    final known = _numbers[text];
    if (known != null) return known;
    if (text.length > _longest || _texts.length == _capacity) return character;
    _texts.add(text);
    return _numbers[text] = _afterLastCodePoint + _texts.length - 1;
  }
}
