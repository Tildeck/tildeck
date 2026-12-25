import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

class WordsField extends StatefulWidget {
  const WordsField({super.key, required this.words, required this.decoration, required this.onChanged});

  final List<String> words;
  final InputDecoration decoration;
  final ValueChanged<List<String>> onChanged;

  static List<String> wordsIn(String text) => [
    for (final word in text.split(','))
      if (word.trim().isNotEmpty) word.trim(),
  ];

  @override
  State<WordsField> createState() => _WordsFieldState();
}

class _WordsFieldState extends State<WordsField> {
  late final _text = TextEditingController(text: widget.words.join(', '));

  @override
  void didUpdateWidget(WordsField old) {
    super.didUpdateWidget(old);
    if (!listEquals(WordsField.wordsIn(_text.text), widget.words)) _text.text = widget.words.join(', ');
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
    controller: _text,
    textDirection: TextDirection.ltr,
    decoration: widget.decoration,
    onChanged: (text) => widget.onChanged(WordsField.wordsIn(text)),
  );
}
