//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class BackupDestinationChange {
  /// Returns a new [BackupDestinationChange] instance.
  BackupDestinationChange({
    required this.keep,
  });

  /// Minimum value: 1
  /// Maximum value: 1000
  int keep;

  @override
  bool operator ==(Object other) => identical(this, other) || other is BackupDestinationChange &&
    other.keep == keep;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (keep.hashCode);

  @override
  String toString() => 'BackupDestinationChange[keep=$keep]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'keep'] = this.keep;
    return json;
  }

  /// Returns a new [BackupDestinationChange] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static BackupDestinationChange? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'keep'), 'Required key "BackupDestinationChange[keep]" is missing from JSON.');
        assert(json[r'keep'] != null, 'Required key "BackupDestinationChange[keep]" has a null value in JSON.');
        return true;
      }());

      return BackupDestinationChange(
        keep: mapValueOfType<int>(json, r'keep')!,
      );
    }
    return null;
  }

  static List<BackupDestinationChange> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <BackupDestinationChange>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = BackupDestinationChange.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, BackupDestinationChange> mapFromJson(dynamic json) {
    final map = <String, BackupDestinationChange>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = BackupDestinationChange.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of BackupDestinationChange-objects as value to a dart map
  static Map<String, List<BackupDestinationChange>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<BackupDestinationChange>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = BackupDestinationChange.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'keep',
  };
}

