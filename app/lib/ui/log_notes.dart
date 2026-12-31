import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../terminal/log_note.dart';
import '../terminal/session_logs.dart';
import '../theme.dart';
import 'action_menu.dart';

Future<LogNote?> _change(
  BuildContext context,
  SessionLogs logs,
  SavedLog log, {
  bool? bookmarked,
  String? comment,
}) async {
  final t = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  try {
    return await logs.changeNote(log, bookmarked: bookmarked, comment: comment);
  } catch (_) {
    messenger.showSnackBar(SnackBar(content: Text(t.logNoteNotSaved)));
    return null;
  }
}

Future<LogNote?> setLogBookmark(BuildContext context, SessionLogs logs, SavedLog log, {required bool on}) =>
    _change(context, logs, log, bookmarked: on);

Future<LogNote?> editLogComment(BuildContext context, SessionLogs logs, SavedLog log) async {
  final now = await logs.noteOf(log).onError<Object>((_, _) => log.note);
  if (!context.mounted) return null;
  final comment = await showDialog<String>(
    context: context,
    builder: (_) => _CommentDialog(comment: now.comment),
  );
  if (comment == null || !context.mounted) return null;
  return _change(context, logs, log, comment: comment);
}

List<PopupMenuEntry<VoidCallback>> logNoteItems(
  BuildContext context,
  LogNote note, {
  required VoidCallback onBookmark,
  required VoidCallback onComment,
}) {
  final t = AppLocalizations.of(context);
  return [
    PopupMenuItem(
      key: const ValueKey('bookmarkLog'),
      value: onBookmark,
      child: MenuLabel(
        note.bookmarked ? Icons.bookmark_remove_outlined : Icons.bookmark_add_outlined,
        note.bookmarked ? t.logBookmarkRemove : t.logBookmark,
      ),
    ),
    PopupMenuItem(
      key: const ValueKey('commentLog'),
      value: onComment,
      child: MenuLabel(Icons.comment_outlined, note.comment.isEmpty ? t.logCommentAdd : t.logCommentEdit),
    ),
  ];
}

class LogNoteText extends StatelessWidget {
  const LogNoteText({super.key, required this.note, this.mostLines});

  final LogNote note;
  final int? mostLines;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(
            note.bookmarked ? Icons.bookmark_rounded : Icons.notes_rounded,
            key: note.bookmarked ? const ValueKey('logBookmarked') : null,
            size: 17,
            color: c.brand,
            semanticLabel: note.bookmarked ? t.logBookmarked : null,
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            note.comment.isEmpty ? t.logBookmarked : note.comment,
            maxLines: mostLines,
            overflow: mostLines == null ? null : TextOverflow.ellipsis,
            style: TextStyle(color: c.ink, fontSize: 13, height: 1.4),
          ),
        ),
      ],
    );
  }
}

class _CommentDialog extends StatefulWidget {
  const _CommentDialog({required this.comment});

  final String comment;

  @override
  State<_CommentDialog> createState() => _CommentDialogState();
}

class _CommentDialogState extends State<_CommentDialog> {
  late final _comment = TextEditingController(text: widget.comment);

  @override
  void dispose() {
    _comment.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(t.logCommentTitle),
      content: SizedBox(
        width: 420,
        child: TextField(
          key: const ValueKey('logComment'),
          controller: _comment,
          autofocus: true,
          minLines: 2,
          maxLines: 6,
          maxLength: longestLogComment,
          decoration: InputDecoration(labelText: t.logCommentLabel, helperText: t.logCommentHelp, helperMaxLines: 3),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(
          key: const ValueKey('saveLogComment'),
          onPressed: () => Navigator.pop(context, _comment.text.trim()),
          child: Text(t.save),
        ),
      ],
    );
  }
}
