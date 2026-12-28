import 'package:flutter/material.dart';

import '../theme.dart';

const panelCode = TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13);

class PanelNote extends StatelessWidget {
  const PanelNote(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(24),
    child: Text(
      text,
      textAlign: TextAlign.center,
      style: TextStyle(color: context.colors.muted, height: 1.5),
    ),
  );
}
