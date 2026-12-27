//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class SharedVaultCursor {
  /// Returns a new [SharedVaultCursor] instance.
  SharedVaultCursor({
    required this.generation,
    required this.revision,
    required this.sealedKey,
    required this.vaultId,
  });

  int generation;

  int revision;

  String sealedKey;

  String vaultId;

  @override
  bool operator ==(Object other) => identical(this, other) || other is SharedVaultCursor &&
    other.generation == generation &&
    other.revision == revision &&
    other.sealedKey == sealedKey &&
    other.vaultId == vaultId;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (generation.hashCode) +
    (revision.hashCode) +
    (sealedKey.hashCode) +
    (vaultId.hashCode);

  @override
  String toString() => 'SharedVaultCursor[generation=$generation, revision=$revision, sealedKey=$sealedKey, vaultId=$vaultId]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'generation'] = this.generation;
      json[r'revision'] = this.revision;
      json[r'sealed_key'] = this.sealedKey;
      json[r'vault_id'] = this.vaultId;
    return json;
  }

  /// Returns a new [SharedVaultCursor] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static SharedVaultCursor? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'generation'), 'Required key "SharedVaultCursor[generation]" is missing from JSON.');
        assert(json[r'generation'] != null, 'Required key "SharedVaultCursor[generation]" has a null value in JSON.');
        assert(json.containsKey(r'revision'), 'Required key "SharedVaultCursor[revision]" is missing from JSON.');
        assert(json[r'revision'] != null, 'Required key "SharedVaultCursor[revision]" has a null value in JSON.');
        assert(json.containsKey(r'sealed_key'), 'Required key "SharedVaultCursor[sealed_key]" is missing from JSON.');
        assert(json[r'sealed_key'] != null, 'Required key "SharedVaultCursor[sealed_key]" has a null value in JSON.');
        assert(json.containsKey(r'vault_id'), 'Required key "SharedVaultCursor[vault_id]" is missing from JSON.');
        assert(json[r'vault_id'] != null, 'Required key "SharedVaultCursor[vault_id]" has a null value in JSON.');
        return true;
      }());

      return SharedVaultCursor(
        generation: mapValueOfType<int>(json, r'generation')!,
        revision: mapValueOfType<int>(json, r'revision')!,
        sealedKey: mapValueOfType<String>(json, r'sealed_key')!,
        vaultId: mapValueOfType<String>(json, r'vault_id')!,
      );
    }
    return null;
  }

  static List<SharedVaultCursor> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <SharedVaultCursor>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = SharedVaultCursor.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, SharedVaultCursor> mapFromJson(dynamic json) {
    final map = <String, SharedVaultCursor>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = SharedVaultCursor.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of SharedVaultCursor-objects as value to a dart map
  static Map<String, List<SharedVaultCursor>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<SharedVaultCursor>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = SharedVaultCursor.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'generation',
    'revision',
    'sealed_key',
    'vault_id',
  };
}

