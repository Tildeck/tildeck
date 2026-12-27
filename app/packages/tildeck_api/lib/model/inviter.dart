//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class Inviter {
  /// Returns a new [Inviter] instance.
  Inviter({
    required this.accountId,
    required this.email,
    required this.receivingKey,
    required this.signingKey,
  });

  String accountId;

  String email;

  String receivingKey;

  String signingKey;

  @override
  bool operator ==(Object other) => identical(this, other) || other is Inviter &&
    other.accountId == accountId &&
    other.email == email &&
    other.receivingKey == receivingKey &&
    other.signingKey == signingKey;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (accountId.hashCode) +
    (email.hashCode) +
    (receivingKey.hashCode) +
    (signingKey.hashCode);

  @override
  String toString() => 'Inviter[accountId=$accountId, email=$email, receivingKey=$receivingKey, signingKey=$signingKey]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'account_id'] = this.accountId;
      json[r'email'] = this.email;
      json[r'receiving_key'] = this.receivingKey;
      json[r'signing_key'] = this.signingKey;
    return json;
  }

  /// Returns a new [Inviter] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static Inviter? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'account_id'), 'Required key "Inviter[account_id]" is missing from JSON.');
        assert(json[r'account_id'] != null, 'Required key "Inviter[account_id]" has a null value in JSON.');
        assert(json.containsKey(r'email'), 'Required key "Inviter[email]" is missing from JSON.');
        assert(json[r'email'] != null, 'Required key "Inviter[email]" has a null value in JSON.');
        assert(json.containsKey(r'receiving_key'), 'Required key "Inviter[receiving_key]" is missing from JSON.');
        assert(json[r'receiving_key'] != null, 'Required key "Inviter[receiving_key]" has a null value in JSON.');
        assert(json.containsKey(r'signing_key'), 'Required key "Inviter[signing_key]" is missing from JSON.');
        assert(json[r'signing_key'] != null, 'Required key "Inviter[signing_key]" has a null value in JSON.');
        return true;
      }());

      return Inviter(
        accountId: mapValueOfType<String>(json, r'account_id')!,
        email: mapValueOfType<String>(json, r'email')!,
        receivingKey: mapValueOfType<String>(json, r'receiving_key')!,
        signingKey: mapValueOfType<String>(json, r'signing_key')!,
      );
    }
    return null;
  }

  static List<Inviter> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <Inviter>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = Inviter.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, Inviter> mapFromJson(dynamic json) {
    final map = <String, Inviter>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = Inviter.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of Inviter-objects as value to a dart map
  static Map<String, List<Inviter>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<Inviter>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = Inviter.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'account_id',
    'email',
    'receiving_key',
    'signing_key',
  };
}

