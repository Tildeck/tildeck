//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class BackupFileView {
  /// Returns a new [BackupFileView] instance.
  BackupFileView({
    required this.createdAt,
    required this.id,
    required this.size,
  });

  DateTime createdAt;

  String id;

  int size;

  @override
  bool operator ==(Object other) => identical(this, other) || other is BackupFileView &&
    other.createdAt == createdAt &&
    other.id == id &&
    other.size == size;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (createdAt.hashCode) +
    (id.hashCode) +
    (size.hashCode);

  @override
  String toString() => 'BackupFileView[createdAt=$createdAt, id=$id, size=$size]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'created_at'] = this.createdAt.toUtc().toIso8601String();
      json[r'id'] = this.id;
      json[r'size'] = this.size;
    return json;
  }

  /// Returns a new [BackupFileView] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static BackupFileView? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'created_at'), 'Required key "BackupFileView[created_at]" is missing from JSON.');
        assert(json[r'created_at'] != null, 'Required key "BackupFileView[created_at]" has a null value in JSON.');
        assert(json.containsKey(r'id'), 'Required key "BackupFileView[id]" is missing from JSON.');
        assert(json[r'id'] != null, 'Required key "BackupFileView[id]" has a null value in JSON.');
        assert(json.containsKey(r'size'), 'Required key "BackupFileView[size]" is missing from JSON.');
        assert(json[r'size'] != null, 'Required key "BackupFileView[size]" has a null value in JSON.');
        return true;
      }());

      return BackupFileView(
        createdAt: mapDateTime(json, r'created_at', r'')!,
        id: mapValueOfType<String>(json, r'id')!,
        size: mapValueOfType<int>(json, r'size')!,
      );
    }
    return null;
  }

  static List<BackupFileView> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <BackupFileView>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = BackupFileView.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, BackupFileView> mapFromJson(dynamic json) {
    final map = <String, BackupFileView>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = BackupFileView.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of BackupFileView-objects as value to a dart map
  static Map<String, List<BackupFileView>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<BackupFileView>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = BackupFileView.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'created_at',
    'id',
    'size',
  };
}

