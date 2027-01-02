//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class NewBackupDestination {
  /// Returns a new [NewBackupDestination] instance.
  NewBackupDestination({
    required this.authKey,
    this.keep = 30,
    required this.options,
    this.totpCode,
  });

  /// The authentication key of the current master password
  String authKey;

  /// Minimum value: 1
  /// Maximum value: 1000
  int keep;

  DestinationOptions options;

  /// Needed when two-factor sign-in is on
  String? totpCode;

  @override
  bool operator ==(Object other) => identical(this, other) || other is NewBackupDestination &&
    other.authKey == authKey &&
    other.keep == keep &&
    other.options == options &&
    other.totpCode == totpCode;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (authKey.hashCode) +
    (keep.hashCode) +
    (options.hashCode) +
    (totpCode == null ? 0 : totpCode!.hashCode);

  @override
  String toString() => 'NewBackupDestination[authKey=$authKey, keep=$keep, options=$options, totpCode=$totpCode]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'auth_key'] = this.authKey;
      json[r'keep'] = this.keep;
      json[r'options'] = this.options;
    if (this.totpCode != null) {
      json[r'totp_code'] = this.totpCode;
    } else {
      json[r'totp_code'] = null;
    }
    return json;
  }

  /// Returns a new [NewBackupDestination] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static NewBackupDestination? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'auth_key'), 'Required key "NewBackupDestination[auth_key]" is missing from JSON.');
        assert(json[r'auth_key'] != null, 'Required key "NewBackupDestination[auth_key]" has a null value in JSON.');
        assert(json.containsKey(r'options'), 'Required key "NewBackupDestination[options]" is missing from JSON.');
        assert(json[r'options'] != null, 'Required key "NewBackupDestination[options]" has a null value in JSON.');
        return true;
      }());

      return NewBackupDestination(
        authKey: mapValueOfType<String>(json, r'auth_key')!,
        keep: mapValueOfType<int>(json, r'keep') ?? 30,
        options: DestinationOptions.fromJson(json[r'options'])!,
        totpCode: mapValueOfType<String>(json, r'totp_code'),
      );
    }
    return null;
  }

  static List<NewBackupDestination> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <NewBackupDestination>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = NewBackupDestination.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, NewBackupDestination> mapFromJson(dynamic json) {
    final map = <String, NewBackupDestination>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = NewBackupDestination.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of NewBackupDestination-objects as value to a dart map
  static Map<String, List<NewBackupDestination>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<NewBackupDestination>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = NewBackupDestination.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'auth_key',
    'options',
  };
}

