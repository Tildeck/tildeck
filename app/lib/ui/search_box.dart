import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';

class SearchBox extends StatefulWidget {
  const SearchBox({super.key, required this.hint, required this.onChanged, this.autofocus = false, this.fieldKey});

  final String hint;
  final ValueChanged<String> onChanged;
  final bool autofocus;
  final Key? fieldKey;

  @override
  State<SearchBox> createState() => _SearchBoxState();
}

class _SearchBoxState extends State<SearchBox> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _changed() {
    setState(() {});
    widget.onChanged(_text.text);
  }

  @override
  Widget build(BuildContext context) => TextField(
    key: widget.fieldKey,
    controller: _text,
    autofocus: widget.autofocus,
    autocorrect: false,
    onChanged: (_) => _changed(),
    decoration: InputDecoration(
      isDense: true,
      hintText: widget.hint,
      prefixIcon: const Icon(Icons.search_rounded, size: 20),
      suffixIcon: _text.text.isEmpty
          ? null
          : IconButton(
              tooltip: AppLocalizations.of(context).clearSearch,
              icon: const Icon(Icons.close_rounded, size: 18),
              onPressed: () {
                _text.clear();
                _changed();
              },
            ),
    ),
  );
}

bool matchesWords(String query, Iterable<String> texts) {
  final words = query.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
  final all = texts.join('\n').toLowerCase();
  return words.every(all.contains);
}
