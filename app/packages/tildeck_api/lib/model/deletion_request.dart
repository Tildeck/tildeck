//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class DeletionRequest {
  /// Returns a new [DeletionRequest] instance.
  DeletionRequest({
    required this.authKey,
    required this.deletionDays,
    this.totpCode,
  });

  /// The authentication key of the current master password
  String authKey;

  /// Days to restore the account that the user was shown; fewer now is refused
  ///
  /// Minimum value: 0
  /// Maximum value: 100000
  int deletionDays;

  /// Needed when two-factor sign-in is on
  String? totpCode;

  @override
  bool operator ==(Object other) => identical(this, other) || other is DeletionRequest &&
    other.authKey == authKey &&
    other.deletionDays == deletionDays &&
    other.totpCode == totpCode;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (authKey.hashCode) +
    (deletionDays.hashCode) +
    (totpCode == null ? 0 : totpCode!.hashCode);

  @override
  String toString() => 'DeletionRequest[authKey=$authKey, deletionDays=$deletionDays, totpCode=$totpCode]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'auth_key'] = this.authKey;
      json[r'deletion_days'] = this.deletionDays;
    if (this.totpCode != null) {
      json[r'totp_code'] = this.totpCode;
    } else {
      json[r'totp_code'] = null;
    }
    return json;
  }

  /// Returns a new [DeletionRequest] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static DeletionRequest? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'auth_key'), 'Required key "DeletionRequest[auth_key]" is missing from JSON.');
        assert(json[r'auth_key'] != null, 'Required key "DeletionRequest[auth_key]" has a null value in JSON.');
        assert(json.containsKey(r'deletion_days'), 'Required key "DeletionRequest[deletion_days]" is missing from JSON.');
        assert(json[r'deletion_days'] != null, 'Required key "DeletionRequest[deletion_days]" has a null value in JSON.');
        return true;
      }());

      return DeletionRequest(
        authKey: mapValueOfType<String>(json, r'auth_key')!,
        deletionDays: mapValueOfType<int>(json, r'deletion_days')!,
        totpCode: mapValueOfType<String>(json, r'totp_code'),
      );
    }
    return null;
  }

  static List<DeletionRequest> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <DeletionRequest>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = DeletionRequest.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, DeletionRequest> mapFromJson(dynamic json) {
    final map = <String, DeletionRequest>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = DeletionRequest.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of DeletionRequest-objects as value to a dart map
  static Map<String, List<DeletionRequest>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<DeletionRequest>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = DeletionRequest.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'auth_key',
    'deletion_days',
  };
}

