//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class BackupDestinationView {
  /// Returns a new [BackupDestinationView] instance.
  BackupDestinationView({
    required this.backedUpAt,
    required this.cleaningFailed,
    required this.createdAt,
    required this.error,
    required this.id,
    required this.keep,
    required this.kind,
    required this.place,
  });

  /// The last good backup
  DateTime? backedUpAt;

  /// Old backups could not be deleted
  bool cleaningFailed;

  DateTime createdAt;

  /// Why the last try failed; absent after a good backup
  String? error;

  String id;

  int keep;

  BackupDestinationViewKindEnum kind;

  /// Where the backups go, without access details
  String place;

  @override
  bool operator ==(Object other) => identical(this, other) || other is BackupDestinationView &&
    other.backedUpAt == backedUpAt &&
    other.cleaningFailed == cleaningFailed &&
    other.createdAt == createdAt &&
    other.error == error &&
    other.id == id &&
    other.keep == keep &&
    other.kind == kind &&
    other.place == place;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (backedUpAt == null ? 0 : backedUpAt!.hashCode) +
    (cleaningFailed.hashCode) +
    (createdAt.hashCode) +
    (error == null ? 0 : error!.hashCode) +
    (id.hashCode) +
    (keep.hashCode) +
    (kind.hashCode) +
    (place.hashCode);

  @override
  String toString() => 'BackupDestinationView[backedUpAt=$backedUpAt, cleaningFailed=$cleaningFailed, createdAt=$createdAt, error=$error, id=$id, keep=$keep, kind=$kind, place=$place]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
    if (this.backedUpAt != null) {
      json[r'backed_up_at'] = this.backedUpAt!.toUtc().toIso8601String();
    } else {
      json[r'backed_up_at'] = null;
    }
      json[r'cleaning_failed'] = this.cleaningFailed;
      json[r'created_at'] = this.createdAt.toUtc().toIso8601String();
    if (this.error != null) {
      json[r'error'] = this.error;
    } else {
      json[r'error'] = null;
    }
      json[r'id'] = this.id;
      json[r'keep'] = this.keep;
      json[r'kind'] = this.kind;
      json[r'place'] = this.place;
    return json;
  }

  /// Returns a new [BackupDestinationView] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static BackupDestinationView? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'backed_up_at'), 'Required key "BackupDestinationView[backed_up_at]" is missing from JSON.');
        assert(json.containsKey(r'cleaning_failed'), 'Required key "BackupDestinationView[cleaning_failed]" is missing from JSON.');
        assert(json[r'cleaning_failed'] != null, 'Required key "BackupDestinationView[cleaning_failed]" has a null value in JSON.');
        assert(json.containsKey(r'created_at'), 'Required key "BackupDestinationView[created_at]" is missing from JSON.');
        assert(json[r'created_at'] != null, 'Required key "BackupDestinationView[created_at]" has a null value in JSON.');
        assert(json.containsKey(r'error'), 'Required key "BackupDestinationView[error]" is missing from JSON.');
        assert(json.containsKey(r'id'), 'Required key "BackupDestinationView[id]" is missing from JSON.');
        assert(json[r'id'] != null, 'Required key "BackupDestinationView[id]" has a null value in JSON.');
        assert(json.containsKey(r'keep'), 'Required key "BackupDestinationView[keep]" is missing from JSON.');
        assert(json[r'keep'] != null, 'Required key "BackupDestinationView[keep]" has a null value in JSON.');
        assert(json.containsKey(r'kind'), 'Required key "BackupDestinationView[kind]" is missing from JSON.');
        assert(json[r'kind'] != null, 'Required key "BackupDestinationView[kind]" has a null value in JSON.');
        assert(json.containsKey(r'place'), 'Required key "BackupDestinationView[place]" is missing from JSON.');
        assert(json[r'place'] != null, 'Required key "BackupDestinationView[place]" has a null value in JSON.');
        return true;
      }());

      return BackupDestinationView(
        backedUpAt: mapDateTime(json, r'backed_up_at', r''),
        cleaningFailed: mapValueOfType<bool>(json, r'cleaning_failed')!,
        createdAt: mapDateTime(json, r'created_at', r'')!,
        error: mapValueOfType<String>(json, r'error'),
        id: mapValueOfType<String>(json, r'id')!,
        keep: mapValueOfType<int>(json, r'keep')!,
        kind: BackupDestinationViewKindEnum.fromJson(json[r'kind'])!,
        place: mapValueOfType<String>(json, r'place')!,
      );
    }
    return null;
  }

  static List<BackupDestinationView> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <BackupDestinationView>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = BackupDestinationView.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, BackupDestinationView> mapFromJson(dynamic json) {
    final map = <String, BackupDestinationView>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = BackupDestinationView.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of BackupDestinationView-objects as value to a dart map
  static Map<String, List<BackupDestinationView>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<BackupDestinationView>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = BackupDestinationView.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'backed_up_at',
    'cleaning_failed',
    'created_at',
    'error',
    'id',
    'keep',
    'kind',
    'place',
  };
}


enum BackupDestinationViewKindEnum {
  s3._(r's3'),
  sftp._(r'sftp'),
  ftp._(r'ftp'),
  webdav._(r'webdav'),
  ;

  /// Instantiate a new enum with the provided value.
  const BackupDestinationViewKindEnum._(this._value);

  /// The underlying value of this enum member.
  final String _value;

  @override
  String toString() => _value;

  /// Encodes this enum as a value suitable for JSON.
  String toJson() => _value;

  /// Returns the instance of [BackupDestinationViewKindEnum] that was successfully decoded
  /// from the passed [value] on success, null otherwise.
  static BackupDestinationViewKindEnum? fromJson(dynamic value) => BackupDestinationViewKindEnumTypeTransformer().decode(value);

  /// Returns a [List] containing instances of [BackupDestinationViewKindEnum]
  /// that were successfully decoded from the passed [JSON][json].
  static List<BackupDestinationViewKindEnum> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <BackupDestinationViewKindEnum>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = BackupDestinationViewKindEnum.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }
}

/// Transformation class that can [encode] an instance of [BackupDestinationViewKindEnum] to String,
/// and [decode] dynamic data back to [BackupDestinationViewKindEnum].
class BackupDestinationViewKindEnumTypeTransformer {
  factory BackupDestinationViewKindEnumTypeTransformer() => _instance ??= const BackupDestinationViewKindEnumTypeTransformer._();

  const BackupDestinationViewKindEnumTypeTransformer._();

  String encode(BackupDestinationViewKindEnum data) => data._value;

  /// Returns the instance of [BackupDestinationViewKindEnum] that was successfully decoded
  /// from the passed [data] value on success, null otherwise.
  ///
  /// If [allowNull] is true and the [dynamic value][data] cannot be decoded successfully,
  /// then null is returned. However, if [allowNull] is false and the [dynamic value][data]
  /// cannot be decoded successfully, then an [UnimplementedError] is thrown.
  ///
  /// The [allowNull] is very handy when an API changes and a new enum value is added or removed,
  /// and users are still using an old app with the old code.
  BackupDestinationViewKindEnum? decode(dynamic data, {bool allowNull = true}) {
    if (data is BackupDestinationViewKindEnum) {
      return data;
    }
    if (data != null) {
      switch (data) {
        case r's3': return BackupDestinationViewKindEnum.s3;
        case r'sftp': return BackupDestinationViewKindEnum.sftp;
        case r'ftp': return BackupDestinationViewKindEnum.ftp;
        case r'webdav': return BackupDestinationViewKindEnum.webdav;
        default:
          if (!allowNull) {
            throw ArgumentError('Unknown enum value to decode: $data');
          }
      }
    }
    return null;
  }

  /// The singleton instance of this transformer.
  static BackupDestinationViewKindEnumTypeTransformer? _instance;
}


