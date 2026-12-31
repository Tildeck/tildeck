import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import 'desktop_sidebar.dart' show isDesktopLayout;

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
    textAlignVertical: TextAlignVertical.center,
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

class ListSearch extends StatelessWidget {
  const ListSearch({super.key, required this.hint, required this.onChanged, this.fieldKey});

  final String hint;
  final ValueChanged<String> onChanged;
  final Key? fieldKey;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Align(
      alignment: AlignmentDirectional.centerStart,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: isDesktopLayout(context) ? 340 : double.infinity),
        child: SearchBox(fieldKey: fieldKey, hint: hint, onChanged: onChanged),
      ),
    ),
  );
}

bool matchesWords(String query, Iterable<String> texts) {
  final words = query.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
  final all = texts.join('\n').toLowerCase();
  return words.every(all.contains);
}
