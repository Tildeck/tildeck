//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class OwnerProof {
  /// Returns a new [OwnerProof] instance.
  OwnerProof({
    required this.authKey,
    this.totpCode,
  });

  /// The authentication key of the current master password
  String authKey;

  /// Needed when two-factor sign-in is on
  String? totpCode;

  @override
  bool operator ==(Object other) => identical(this, other) || other is OwnerProof &&
    other.authKey == authKey &&
    other.totpCode == totpCode;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (authKey.hashCode) +
    (totpCode == null ? 0 : totpCode!.hashCode);

  @override
  String toString() => 'OwnerProof[authKey=$authKey, totpCode=$totpCode]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'auth_key'] = this.authKey;
    if (this.totpCode != null) {
      json[r'totp_code'] = this.totpCode;
    } else {
      json[r'totp_code'] = null;
    }
    return json;
  }

  /// Returns a new [OwnerProof] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static OwnerProof? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'auth_key'), 'Required key "OwnerProof[auth_key]" is missing from JSON.');
        assert(json[r'auth_key'] != null, 'Required key "OwnerProof[auth_key]" has a null value in JSON.');
        return true;
      }());

      return OwnerProof(
        authKey: mapValueOfType<String>(json, r'auth_key')!,
        totpCode: mapValueOfType<String>(json, r'totp_code'),
      );
    }
    return null;
  }

  static List<OwnerProof> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <OwnerProof>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = OwnerProof.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, OwnerProof> mapFromJson(dynamic json) {
    final map = <String, OwnerProof>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = OwnerProof.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of OwnerProof-objects as value to a dart map
  static Map<String, List<OwnerProof>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<OwnerProof>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = OwnerProof.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'auth_key',
  };
}

