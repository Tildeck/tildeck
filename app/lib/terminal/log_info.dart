import 'log_note.dart';

class LogInfo {
  const LogInfo({
    required this.vaultId,
    required this.label,
    required this.startedAt,
    this.hostId,
    this.endedAt,
    this.device,
    this.connections = const [],
    this.note = noLogNote,
    this.convertedAt,
    this.synced = false,
  });

  final String vaultId;
  final String label;
  final String? hostId;
  final DateTime startedAt;
  final DateTime? endedAt;
  final String? device;
  final List<String> connections;
  final LogNote note;
  final DateTime? convertedAt;
  final bool synced;

  LogInfo copyWith({DateTime? endedAt, List<String>? connections, LogNote? note, bool? synced}) => LogInfo(
    vaultId: vaultId,
    label: label,
    hostId: hostId,
    startedAt: startedAt,
    endedAt: endedAt ?? this.endedAt,
    device: device,
    connections: connections ?? this.connections,
    note: note ?? this.note,
    convertedAt: convertedAt,
    synced: synced ?? this.synced,
  );

  LogInfo movedTo(String vaultId, Map<String, String> movedIds) => LogInfo(
    vaultId: vaultId,
    label: label,
    hostId: movedIds[hostId] ?? hostId,
    startedAt: startedAt,
    endedAt: endedAt,
    device: device,
    connections: [for (final id in connections) movedIds[id] ?? id],
    note: note,
    convertedAt: convertedAt,
    synced: synced,
  );

  Map<String, Object?> toJson() => {
    'vault_id': vaultId,
    'label': label,
    'host_id': ?hostId,
    'started_at': startedAt.toUtc().toIso8601String(),
    'ended_at': ?endedAt?.toUtc().toIso8601String(),
    'device': ?device,
    'connections': connections,
    'bookmarked': note.bookmarked,
    'comment': note.comment,
    'converted_at': ?convertedAt?.toUtc().toIso8601String(),
    if (synced) 'synced': true,
  };

  static LogInfo fromJson(Map<String, dynamic> json) {
    DateTime? time(String key) => json[key] == null ? null : DateTime.parse(json[key] as String).toLocal();
    return LogInfo(
      vaultId: json['vault_id'] as String,
      label: json['label'] as String,
      hostId: json['host_id'] as String?,
      startedAt: time('started_at')!,
      endedAt: time('ended_at'),
      device: json['device'] as String?,
      connections: (json['connections'] as List).cast<String>(),
      note: (bookmarked: json['bookmarked'] as bool, comment: json['comment'] as String),
      convertedAt: time('converted_at'),
      synced: json['synced'] == true,
    );
  }
}
