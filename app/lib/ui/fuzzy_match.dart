const firmMatch = 40;

final _letter = RegExp(r'[\p{L}\p{N}]', unicode: true);

bool _startsWordAt(String text, int at) => at == 0 || !_letter.hasMatch(text[at - 1]);

int? _firm(String word, String text) {
  if (text == word) return 100;
  var at = text.indexOf(word);
  if (at < 0) return null;
  if (at == 0) return 90;
  while (at >= 0) {
    if (_startsWordAt(text, at)) return 80;
    at = text.indexOf(word, at + 1);
  }
  return 60;
}

int? _inOrder(String word, String text) {
  var end = 0;
  for (var i = 0; i < word.length; i++) {
    end = text.indexOf(word[i], end) + 1;
    if (end == 0) return null;
  }
  var start = end;
  for (var i = word.length - 1; i >= 0; i--) {
    start = text.lastIndexOf(word[i], start - 1);
  }
  final gaps = end - start - word.length;
  return (_startsWordAt(text, start) ? 30 : 20) - gaps.clamp(0, 19);
}

int? matchScore(String query, {required String title, String detail = '', String kind = '', bool loosely = true}) {
  final words = query.toLowerCase().split(RegExp(r'\s+')).where((word) => word.isNotEmpty).toList();
  if (words.isEmpty) return 0;
  final (inTitle, inDetail, inKind) = (title.toLowerCase(), detail.toLowerCase(), kind.toLowerCase());
  var sum = 0;
  for (final word in words) {
    final score =
        _firm(word, inTitle) ??
        switch (_firm(word, inDetail)) {
          final found? => found ~/ 2,
          null => _firm(word, inKind) == null ? null : 10,
        } ??
        (loosely ? _inOrder(word, inTitle) : null);
    if (score == null) return null;
    sum += score;
  }
  return sum ~/ words.length;
}
