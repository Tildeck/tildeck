part of 'models.dart';

class SessionLogEntry extends VaultEntry {
  const SessionLogEntry({
    required super.id,
    required this.logId,
    required this.hostId,
    required this.label,
    required this.startedAt,
    required this.endedAt,
    required this.device,
    required this.connections,
    required this.note,
    required this.textBytes,
    required this.cut,
    required this.damaged,
    required this.gzippedText,
  });

  static const recordType = 'session_log';

  final String logId;
  final String hostId;
  final String label;
  final DateTime startedAt;
  final DateTime endedAt;
  final String device;
  final List<String> connections;
  final LogNote note;
  final int textBytes;
  final bool cut;
  final bool damaged;
  final String gzippedText;

  SessionLogEntry changed({String? id, LogNote? note}) =>
      VaultEntry.fromJson(id ?? this.id, type, {
            ...newerFields,
            ...dataJson(),
            if (note != null) ...{'bookmarked': note.bookmarked, 'comment': note.comment},
          })
          as SessionLogEntry;

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {
    'log_id': logId,
    'host_id': hostId,
    'label': label,
    'started_at': startedAt.toUtc().toIso8601String(),
    'ended_at': endedAt.toUtc().toIso8601String(),
    'device': device,
    'connections': connections,
    'bookmarked': note.bookmarked,
    'comment': note.comment,
    'text_bytes': textBytes,
    'cut': cut,
    'damaged': damaged,
    'gzipped_text': gzippedText,
  };

  static SessionLogEntry fromJson(String id, Map<String, dynamic> d) => SessionLogEntry(
    id: id,
    logId: d['log_id'] as String,
    hostId: d['host_id'] as String,
    label: d['label'] as String,
    startedAt: DateTime.parse(d['started_at'] as String).toLocal(),
    endedAt: DateTime.parse(d['ended_at'] as String).toLocal(),
    device: d['device'] as String,
    connections: (d['connections'] as List).cast<String>(),
    note: (bookmarked: d['bookmarked'] as bool, comment: d['comment'] as String),
    textBytes: d['text_bytes'] as int,
    cut: d['cut'] as bool,
    damaged: d['damaged'] as bool,
    gzippedText: d['gzipped_text'] as String,
  );
}
