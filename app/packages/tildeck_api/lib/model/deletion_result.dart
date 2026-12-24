//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class DeletionResult {
  /// Returns a new [DeletionResult] instance.
  DeletionResult({
    this.eraseAt,
  });

  /// Until then the account can be restored; absent when it was erased at once
  DateTime? eraseAt;

  @override
  bool operator ==(Object other) => identical(this, other) || other is DeletionResult &&
    other.eraseAt == eraseAt;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (eraseAt == null ? 0 : eraseAt!.hashCode);

  @override
  String toString() => 'DeletionResult[eraseAt=$eraseAt]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
    if (this.eraseAt != null) {
      json[r'erase_at'] = this.eraseAt!.toUtc().toIso8601String();
    } else {
      json[r'erase_at'] = null;
    }
    return json;
  }

  /// Returns a new [DeletionResult] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static DeletionResult? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        return true;
      }());

      return DeletionResult(
        eraseAt: mapDateTime(json, r'erase_at', r''),
      );
    }
    return null;
  }

  static List<DeletionResult> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <DeletionResult>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = DeletionResult.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, DeletionResult> mapFromJson(dynamic json) {
    final map = <String, DeletionResult>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = DeletionResult.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of DeletionResult-objects as value to a dart map
  static Map<String, List<DeletionResult>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<DeletionResult>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = DeletionResult.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
  };
}

