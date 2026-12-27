//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class SharedConflict {
  /// Returns a new [SharedConflict] instance.
  SharedConflict({
    required this.current,
    required this.id,
    required this.reason,
  });

  SharedRecordView? current;

  String id;

  SharedConflictReasonEnum reason;

  @override
  bool operator ==(Object other) => identical(this, other) || other is SharedConflict &&
    other.current == current &&
    other.id == id &&
    other.reason == reason;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (current == null ? 0 : current!.hashCode) +
    (id.hashCode) +
    (reason.hashCode);

  @override
  String toString() => 'SharedConflict[current=$current, id=$id, reason=$reason]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
    if (this.current != null) {
      json[r'current'] = this.current;
    } else {
      json[r'current'] = null;
    }
      json[r'id'] = this.id;
      json[r'reason'] = this.reason;
    return json;
  }

  /// Returns a new [SharedConflict] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static SharedConflict? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'current'), 'Required key "SharedConflict[current]" is missing from JSON.');
        assert(json.containsKey(r'id'), 'Required key "SharedConflict[id]" is missing from JSON.');
        assert(json[r'id'] != null, 'Required key "SharedConflict[id]" has a null value in JSON.');
        assert(json.containsKey(r'reason'), 'Required key "SharedConflict[reason]" is missing from JSON.');
        assert(json[r'reason'] != null, 'Required key "SharedConflict[reason]" has a null value in JSON.');
        return true;
      }());

      return SharedConflict(
        current: SharedRecordView.fromJson(json[r'current']),
        id: mapValueOfType<String>(json, r'id')!,
        reason: SharedConflictReasonEnum.fromJson(json[r'reason'])!,
      );
    }
    return null;
  }

  static List<SharedConflict> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <SharedConflict>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = SharedConflict.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, SharedConflict> mapFromJson(dynamic json) {
    final map = <String, SharedConflict>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = SharedConflict.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of SharedConflict-objects as value to a dart map
  static Map<String, List<SharedConflict>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<SharedConflict>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = SharedConflict.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'current',
    'id',
    'reason',
  };
}


enum SharedConflictReasonEnum {
  versionConflict._(r'version_conflict'),
  ;

  /// Instantiate a new enum with the provided value.
  const SharedConflictReasonEnum._(this._value);

  /// The underlying value of this enum member.
  final String _value;

  @override
  String toString() => _value;

  /// Encodes this enum as a value suitable for JSON.
  String toJson() => _value;

  /// Returns the instance of [SharedConflictReasonEnum] that was successfully decoded
  /// from the passed [value] on success, null otherwise.
  static SharedConflictReasonEnum? fromJson(dynamic value) => SharedConflictReasonEnumTypeTransformer().decode(value);

  /// Returns a [List] containing instances of [SharedConflictReasonEnum]
  /// that were successfully decoded from the passed [JSON][json].
  static List<SharedConflictReasonEnum> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <SharedConflictReasonEnum>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = SharedConflictReasonEnum.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }
}

/// Transformation class that can [encode] an instance of [SharedConflictReasonEnum] to String,
/// and [decode] dynamic data back to [SharedConflictReasonEnum].
class SharedConflictReasonEnumTypeTransformer {
  factory SharedConflictReasonEnumTypeTransformer() => _instance ??= const SharedConflictReasonEnumTypeTransformer._();

  const SharedConflictReasonEnumTypeTransformer._();

  String encode(SharedConflictReasonEnum data) => data._value;

  /// Returns the instance of [SharedConflictReasonEnum] that was successfully decoded
  /// from the passed [data] value on success, null otherwise.
  ///
  /// If [allowNull] is true and the [dynamic value][data] cannot be decoded successfully,
  /// then null is returned. However, if [allowNull] is false and the [dynamic value][data]
  /// cannot be decoded successfully, then an [UnimplementedError] is thrown.
  ///
  /// The [allowNull] is very handy when an API changes and a new enum value is added or removed,
  /// and users are still using an old app with the old code.
  SharedConflictReasonEnum? decode(dynamic data, {bool allowNull = true}) {
    if (data is SharedConflictReasonEnum) {
      return data;
    }
    if (data != null) {
      switch (data) {
        case r'version_conflict': return SharedConflictReasonEnum.versionConflict;
        default:
          if (!allowNull) {
            throw ArgumentError('Unknown enum value to decode: $data');
          }
      }
    }
    return null;
  }

  /// The singleton instance of this transformer.
  static SharedConflictReasonEnumTypeTransformer? _instance;
}


