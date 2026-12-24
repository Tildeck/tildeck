import 'package:flutter/material.dart';

import '../theme.dart';

class SuggestionField extends StatefulWidget {
  const SuggestionField({
    super.key,
    required this.controller,
    this.focusNode,
    required this.suggestionsFor,
    required this.onChosen,
    this.fieldKey,
    this.decoration = const InputDecoration(),
    this.onSubmitted,
    this.autofocus = false,
  });

  final TextEditingController controller;
  final FocusNode? focusNode;
  final List<String> Function(String typed) suggestionsFor;
  final ValueChanged<String> onChosen;
  final Key? fieldKey;
  final InputDecoration decoration;
  final ValueChanged<String>? onSubmitted;
  final bool autofocus;

  @override
  State<SuggestionField> createState() => _SuggestionFieldState();
}

class _SuggestionFieldState extends State<SuggestionField> {
  late final _focus = widget.focusNode ?? FocusNode();

  @override
  void dispose() {
    if (widget.focusNode == null) _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) => RawAutocomplete<String>(
        textEditingController: widget.controller,
        focusNode: _focus,
        optionsBuilder: (value) => widget.suggestionsFor(value.text),
        onSelected: widget.onChosen,
        fieldViewBuilder: (context, controller, focus, chooseHighlighted) => TextField(
          key: widget.fieldKey,
          controller: controller,
          focusNode: focus,
          autofocus: widget.autofocus,
          onSubmitted: (text) {
            final submitted = widget.onSubmitted;
            submitted == null ? chooseHighlighted() : submitted(text);
          },
          decoration: widget.decoration,
        ),
        optionsViewBuilder: (context, choose, options) => SuggestionList(
          maxWidth: box.maxWidth,
          children: [
            for (final option in options)
              ListTile(
                key: ValueKey('suggestion-$option'),
                dense: true,
                title: Text(option),
                onTap: () => choose(option),
              ),
          ],
        ),
      ),
    );
  }
}

class SuggestionList extends StatelessWidget {
  const SuggestionList({super.key, required this.maxWidth, required this.children});

  final double maxWidth;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Align(
      alignment: AlignmentDirectional.topStart,
      child: Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Material(
          color: c.surface,
          elevation: 8,
          shadowColor: c.shadow,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: c.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: 220),
            child: ListView(padding: const EdgeInsets.symmetric(vertical: 4), shrinkWrap: true, children: children),
          ),
        ),
      ),
    );
  }
}
