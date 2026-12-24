//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class RecoveryKeyChange {
  /// Returns a new [RecoveryKeyChange] instance.
  RecoveryKeyChange({
    required this.authKey,
    required this.recoveryAuthKey,
    this.totpCode,
    required this.wrapRk,
  });

  /// The authentication key of the current master password
  String authKey;

  String recoveryAuthKey;

  /// Needed when two-factor sign-in is on
  String? totpCode;

  ModelSealed wrapRk;

  @override
  bool operator ==(Object other) => identical(this, other) || other is RecoveryKeyChange &&
    other.authKey == authKey &&
    other.recoveryAuthKey == recoveryAuthKey &&
    other.totpCode == totpCode &&
    other.wrapRk == wrapRk;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (authKey.hashCode) +
    (recoveryAuthKey.hashCode) +
    (totpCode == null ? 0 : totpCode!.hashCode) +
    (wrapRk.hashCode);

  @override
  String toString() => 'RecoveryKeyChange[authKey=$authKey, recoveryAuthKey=$recoveryAuthKey, totpCode=$totpCode, wrapRk=$wrapRk]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'auth_key'] = this.authKey;
      json[r'recovery_auth_key'] = this.recoveryAuthKey;
    if (this.totpCode != null) {
      json[r'totp_code'] = this.totpCode;
    } else {
      json[r'totp_code'] = null;
    }
      json[r'wrap_rk'] = this.wrapRk;
    return json;
  }

  /// Returns a new [RecoveryKeyChange] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static RecoveryKeyChange? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'auth_key'), 'Required key "RecoveryKeyChange[auth_key]" is missing from JSON.');
        assert(json[r'auth_key'] != null, 'Required key "RecoveryKeyChange[auth_key]" has a null value in JSON.');
        assert(json.containsKey(r'recovery_auth_key'), 'Required key "RecoveryKeyChange[recovery_auth_key]" is missing from JSON.');
        assert(json[r'recovery_auth_key'] != null, 'Required key "RecoveryKeyChange[recovery_auth_key]" has a null value in JSON.');
        assert(json.containsKey(r'wrap_rk'), 'Required key "RecoveryKeyChange[wrap_rk]" is missing from JSON.');
        assert(json[r'wrap_rk'] != null, 'Required key "RecoveryKeyChange[wrap_rk]" has a null value in JSON.');
        return true;
      }());

      return RecoveryKeyChange(
        authKey: mapValueOfType<String>(json, r'auth_key')!,
        recoveryAuthKey: mapValueOfType<String>(json, r'recovery_auth_key')!,
        totpCode: mapValueOfType<String>(json, r'totp_code'),
        wrapRk: ModelSealed.fromJson(json[r'wrap_rk'])!,
      );
    }
    return null;
  }

  static List<RecoveryKeyChange> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <RecoveryKeyChange>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = RecoveryKeyChange.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, RecoveryKeyChange> mapFromJson(dynamic json) {
    final map = <String, RecoveryKeyChange>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = RecoveryKeyChange.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of RecoveryKeyChange-objects as value to a dart map
  static Map<String, List<RecoveryKeyChange>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<RecoveryKeyChange>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = RecoveryKeyChange.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'auth_key',
    'recovery_auth_key',
    'wrap_rk',
  };
}

