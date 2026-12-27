//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class NewSharedRecord {
  /// Returns a new [NewSharedRecord] instance.
  NewSharedRecord({
    required this.ct,
    required this.deleted,
    required this.id,
    required this.nonce,
    required this.signature,
    required this.version,
  });

  String ct;

  bool deleted;

  String id;

  String nonce;

  String signature;

  /// Minimum value: 1
  /// Maximum value: 2147483647
  int version;

  @override
  bool operator ==(Object other) => identical(this, other) || other is NewSharedRecord &&
    other.ct == ct &&
    other.deleted == deleted &&
    other.id == id &&
    other.nonce == nonce &&
    other.signature == signature &&
    other.version == version;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (ct.hashCode) +
    (deleted.hashCode) +
    (id.hashCode) +
    (nonce.hashCode) +
    (signature.hashCode) +
    (version.hashCode);

  @override
  String toString() => 'NewSharedRecord[ct=$ct, deleted=$deleted, id=$id, nonce=$nonce, signature=$signature, version=$version]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'ct'] = this.ct;
      json[r'deleted'] = this.deleted;
      json[r'id'] = this.id;
      json[r'nonce'] = this.nonce;
      json[r'signature'] = this.signature;
      json[r'version'] = this.version;
    return json;
  }

  /// Returns a new [NewSharedRecord] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static NewSharedRecord? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'ct'), 'Required key "NewSharedRecord[ct]" is missing from JSON.');
        assert(json[r'ct'] != null, 'Required key "NewSharedRecord[ct]" has a null value in JSON.');
        assert(json.containsKey(r'deleted'), 'Required key "NewSharedRecord[deleted]" is missing from JSON.');
        assert(json[r'deleted'] != null, 'Required key "NewSharedRecord[deleted]" has a null value in JSON.');
        assert(json.containsKey(r'id'), 'Required key "NewSharedRecord[id]" is missing from JSON.');
        assert(json[r'id'] != null, 'Required key "NewSharedRecord[id]" has a null value in JSON.');
        assert(json.containsKey(r'nonce'), 'Required key "NewSharedRecord[nonce]" is missing from JSON.');
        assert(json[r'nonce'] != null, 'Required key "NewSharedRecord[nonce]" has a null value in JSON.');
        assert(json.containsKey(r'signature'), 'Required key "NewSharedRecord[signature]" is missing from JSON.');
        assert(json[r'signature'] != null, 'Required key "NewSharedRecord[signature]" has a null value in JSON.');
        assert(json.containsKey(r'version'), 'Required key "NewSharedRecord[version]" is missing from JSON.');
        assert(json[r'version'] != null, 'Required key "NewSharedRecord[version]" has a null value in JSON.');
        return true;
      }());

      return NewSharedRecord(
        ct: mapValueOfType<String>(json, r'ct')!,
        deleted: mapValueOfType<bool>(json, r'deleted')!,
        id: mapValueOfType<String>(json, r'id')!,
        nonce: mapValueOfType<String>(json, r'nonce')!,
        signature: mapValueOfType<String>(json, r'signature')!,
        version: mapValueOfType<int>(json, r'version')!,
      );
    }
    return null;
  }

  static List<NewSharedRecord> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <NewSharedRecord>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = NewSharedRecord.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, NewSharedRecord> mapFromJson(dynamic json) {
    final map = <String, NewSharedRecord>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = NewSharedRecord.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of NewSharedRecord-objects as value to a dart map
  static Map<String, List<NewSharedRecord>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<NewSharedRecord>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = NewSharedRecord.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'ct',
    'deleted',
    'id',
    'nonce',
    'signature',
    'version',
  };
}

