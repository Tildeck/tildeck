//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class AccessNotice {
  /// Returns a new [AccessNotice] instance.
  AccessNotice({
    required this.accountId,
    required this.givenBy,
    required this.staysAsReader,
    required this.vaultId,
  });

  String accountId;

  String givenBy;

  bool staysAsReader;

  String vaultId;

  @override
  bool operator ==(Object other) => identical(this, other) || other is AccessNotice &&
    other.accountId == accountId &&
    other.givenBy == givenBy &&
    other.staysAsReader == staysAsReader &&
    other.vaultId == vaultId;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (accountId.hashCode) +
    (givenBy.hashCode) +
    (staysAsReader.hashCode) +
    (vaultId.hashCode);

  @override
  String toString() => 'AccessNotice[accountId=$accountId, givenBy=$givenBy, staysAsReader=$staysAsReader, vaultId=$vaultId]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'account_id'] = this.accountId;
      json[r'given_by'] = this.givenBy;
      json[r'stays_as_reader'] = this.staysAsReader;
      json[r'vault_id'] = this.vaultId;
    return json;
  }

  /// Returns a new [AccessNotice] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static AccessNotice? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'account_id'), 'Required key "AccessNotice[account_id]" is missing from JSON.');
        assert(json[r'account_id'] != null, 'Required key "AccessNotice[account_id]" has a null value in JSON.');
        assert(json.containsKey(r'given_by'), 'Required key "AccessNotice[given_by]" is missing from JSON.');
        assert(json[r'given_by'] != null, 'Required key "AccessNotice[given_by]" has a null value in JSON.');
        assert(json.containsKey(r'stays_as_reader'), 'Required key "AccessNotice[stays_as_reader]" is missing from JSON.');
        assert(json[r'stays_as_reader'] != null, 'Required key "AccessNotice[stays_as_reader]" has a null value in JSON.');
        assert(json.containsKey(r'vault_id'), 'Required key "AccessNotice[vault_id]" is missing from JSON.');
        assert(json[r'vault_id'] != null, 'Required key "AccessNotice[vault_id]" has a null value in JSON.');
        return true;
      }());

      return AccessNotice(
        accountId: mapValueOfType<String>(json, r'account_id')!,
        givenBy: mapValueOfType<String>(json, r'given_by')!,
        staysAsReader: mapValueOfType<bool>(json, r'stays_as_reader')!,
        vaultId: mapValueOfType<String>(json, r'vault_id')!,
      );
    }
    return null;
  }

  static List<AccessNotice> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <AccessNotice>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = AccessNotice.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, AccessNotice> mapFromJson(dynamic json) {
    final map = <String, AccessNotice>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = AccessNotice.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of AccessNotice-objects as value to a dart map
  static Map<String, List<AccessNotice>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<AccessNotice>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = AccessNotice.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'account_id',
    'given_by',
    'stays_as_reader',
    'vault_id',
  };
}

