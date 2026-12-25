import 'dart:convert';
import 'dart:io';

typedef LogNote = ({bool bookmarked, String comment});

const noLogNote = (bookmarked: false, comment: '');
const _unreadableLogNote = (bookmarked: true, comment: '');
const longestLogComment = 500;

File logNoteFile(File log) =>
    File([log.parent.path, 'notes', log.path.substring(log.parent.path.length + 1)].join(Platform.pathSeparator));

Future<LogNote> readLogNote(File log) async {
  try {
    final saved = jsonDecode(await logNoteFile(log).readAsString());
    if (saved is! Map) return _unreadableLogNote;
    final comment = saved['comment'];
    return (bookmarked: saved['bookmarked'] != false, comment: comment is String ? comment : '');
  } on PathNotFoundException {
    return noLogNote;
  } on FileSystemException {
    return _unreadableLogNote;
  } on FormatException {
    return _unreadableLogNote;
  }
}

Future<LogNote> changeLogNote(File log, {bool? bookmarked, String? comment}) async {
  final now = await readLogNote(log);
  final note = (bookmarked: bookmarked ?? now.bookmarked, comment: comment ?? now.comment);
  await writeLogNote(log, note);
  return note;
}

Future<void> writeLogNote(File log, LogNote note) async {
  if (!await log.exists()) throw PathNotFoundException(log.path, const OSError());
  final file = logNoteFile(log);
  if (note == noLogNote) {
    if (await file.exists()) await file.delete();
    return;
  }
  await file.parent.create();
  final fresh = File('${file.path}.new');
  await fresh.writeAsString(jsonEncode({'bookmarked': note.bookmarked, 'comment': note.comment}), flush: true);
  await fresh.rename(file.path);
}
