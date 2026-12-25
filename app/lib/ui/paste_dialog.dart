import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/terminal_session.dart';
import '../theme.dart';

String withoutEnterAtEnd(String command) => command.replaceFirst(RegExp(r'[\r\n]\s*$'), '');

List<String> linesOf(String text) => text.replaceFirst(RegExp(r'(\r\n|\r|\n)$'), '').split(RegExp(r'\r\n|\r|\n'));

Future<bool> confirmLines(BuildContext context, String text, {String? title, String? action, bool runs = true}) async =>
    await showDialog<bool>(
      context: context,
      builder: (_) => _LinesDialog(lines: linesOf(text), title: title, action: action, runs: runs),
    ) ??
    false;

Future<bool> confirmSnippetLines(BuildContext context, TerminalSession session, String command) async {
  final lines = linesOf(command).length;
  if (lines < 2 || !session.runsPastedLines) return true;
  final t = AppLocalizations.of(context);
  return confirmLines(context, command, title: t.runLinesTitle(lines), action: t.runSnippet);
}

class _LinesDialog extends StatelessWidget {
  const _LinesDialog({required this.lines, this.title, this.action, required this.runs});

  final List<String> lines;
  final String? title;
  final String? action;
  final bool runs;

  static const _shownLines = 200;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return AlertDialog(
      title: Text(title ?? t.pasteLinesTitle(lines.length)),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (runs) ...[Text(t.pasteLinesBody, style: TextStyle(color: c.muted)), const SizedBox(height: 12)],
            Flexible(
              child: Container(
                constraints: const BoxConstraints(maxHeight: 240),
                decoration: BoxDecoration(
                  color: c.well,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: c.line),
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    [...lines.take(_shownLines), if (lines.length > _shownLines) '...'].join('\n'),
                    key: const ValueKey('linesPreview'),
                    textDirection: TextDirection.ltr,
                    textAlign: TextAlign.left,
                    style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12.5),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t.cancel)),
        FilledButton(
          key: const ValueKey('confirmLines'),
          autofocus: true,
          onPressed: () => Navigator.pop(context, true),
          child: Text(action ?? t.paste),
        ),
      ],
    );
  }
}
