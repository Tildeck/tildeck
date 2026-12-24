//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class EmailChange {
  /// Returns a new [EmailChange] instance.
  EmailChange({
    required this.authKey,
    required this.email,
    this.totpCode,
  });

  /// The authentication key of the current master password
  String authKey;

  String email;

  /// Needed when two-factor sign-in is on
  String? totpCode;

  @override
  bool operator ==(Object other) => identical(this, other) || other is EmailChange &&
    other.authKey == authKey &&
    other.email == email &&
    other.totpCode == totpCode;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (authKey.hashCode) +
    (email.hashCode) +
    (totpCode == null ? 0 : totpCode!.hashCode);

  @override
  String toString() => 'EmailChange[authKey=$authKey, email=$email, totpCode=$totpCode]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'auth_key'] = this.authKey;
      json[r'email'] = this.email;
    if (this.totpCode != null) {
      json[r'totp_code'] = this.totpCode;
    } else {
      json[r'totp_code'] = null;
    }
    return json;
  }

  /// Returns a new [EmailChange] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static EmailChange? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'auth_key'), 'Required key "EmailChange[auth_key]" is missing from JSON.');
        assert(json[r'auth_key'] != null, 'Required key "EmailChange[auth_key]" has a null value in JSON.');
        assert(json.containsKey(r'email'), 'Required key "EmailChange[email]" is missing from JSON.');
        assert(json[r'email'] != null, 'Required key "EmailChange[email]" has a null value in JSON.');
        return true;
      }());

      return EmailChange(
        authKey: mapValueOfType<String>(json, r'auth_key')!,
        email: mapValueOfType<String>(json, r'email')!,
        totpCode: mapValueOfType<String>(json, r'totp_code'),
      );
    }
    return null;
  }

  static List<EmailChange> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <EmailChange>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = EmailChange.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, EmailChange> mapFromJson(dynamic json) {
    final map = <String, EmailChange>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = EmailChange.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of EmailChange-objects as value to a dart map
  static Map<String, List<EmailChange>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<EmailChange>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = EmailChange.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'auth_key',
    'email',
  };
}

