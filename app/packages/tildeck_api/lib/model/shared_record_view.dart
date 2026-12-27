//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class SharedRecordView {
  /// Returns a new [SharedRecordView] instance.
  SharedRecordView({
    required this.author,
    required this.ct,
    required this.deleted,
    required this.id,
    required this.nonce,
    required this.revision,
    required this.signature,
    required this.version,
  });

  String author;

  String ct;

  bool deleted;

  String id;

  String nonce;

  int revision;

  String signature;

  /// Minimum value: 1
  /// Maximum value: 2147483647
  int version;

  @override
  bool operator ==(Object other) => identical(this, other) || other is SharedRecordView &&
    other.author == author &&
    other.ct == ct &&
    other.deleted == deleted &&
    other.id == id &&
    other.nonce == nonce &&
    other.revision == revision &&
    other.signature == signature &&
    other.version == version;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (author.hashCode) +
    (ct.hashCode) +
    (deleted.hashCode) +
    (id.hashCode) +
    (nonce.hashCode) +
    (revision.hashCode) +
    (signature.hashCode) +
    (version.hashCode);

  @override
  String toString() => 'SharedRecordView[author=$author, ct=$ct, deleted=$deleted, id=$id, nonce=$nonce, revision=$revision, signature=$signature, version=$version]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'author'] = this.author;
      json[r'ct'] = this.ct;
      json[r'deleted'] = this.deleted;
      json[r'id'] = this.id;
      json[r'nonce'] = this.nonce;
      json[r'revision'] = this.revision;
      json[r'signature'] = this.signature;
      json[r'version'] = this.version;
    return json;
  }

  /// Returns a new [SharedRecordView] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static SharedRecordView? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'author'), 'Required key "SharedRecordView[author]" is missing from JSON.');
        assert(json[r'author'] != null, 'Required key "SharedRecordView[author]" has a null value in JSON.');
        assert(json.containsKey(r'ct'), 'Required key "SharedRecordView[ct]" is missing from JSON.');
        assert(json[r'ct'] != null, 'Required key "SharedRecordView[ct]" has a null value in JSON.');
        assert(json.containsKey(r'deleted'), 'Required key "SharedRecordView[deleted]" is missing from JSON.');
        assert(json[r'deleted'] != null, 'Required key "SharedRecordView[deleted]" has a null value in JSON.');
        assert(json.containsKey(r'id'), 'Required key "SharedRecordView[id]" is missing from JSON.');
        assert(json[r'id'] != null, 'Required key "SharedRecordView[id]" has a null value in JSON.');
        assert(json.containsKey(r'nonce'), 'Required key "SharedRecordView[nonce]" is missing from JSON.');
        assert(json[r'nonce'] != null, 'Required key "SharedRecordView[nonce]" has a null value in JSON.');
        assert(json.containsKey(r'revision'), 'Required key "SharedRecordView[revision]" is missing from JSON.');
        assert(json[r'revision'] != null, 'Required key "SharedRecordView[revision]" has a null value in JSON.');
        assert(json.containsKey(r'signature'), 'Required key "SharedRecordView[signature]" is missing from JSON.');
        assert(json[r'signature'] != null, 'Required key "SharedRecordView[signature]" has a null value in JSON.');
        assert(json.containsKey(r'version'), 'Required key "SharedRecordView[version]" is missing from JSON.');
        assert(json[r'version'] != null, 'Required key "SharedRecordView[version]" has a null value in JSON.');
        return true;
      }());

      return SharedRecordView(
        author: mapValueOfType<String>(json, r'author')!,
        ct: mapValueOfType<String>(json, r'ct')!,
        deleted: mapValueOfType<bool>(json, r'deleted')!,
        id: mapValueOfType<String>(json, r'id')!,
        nonce: mapValueOfType<String>(json, r'nonce')!,
        revision: mapValueOfType<int>(json, r'revision')!,
        signature: mapValueOfType<String>(json, r'signature')!,
        version: mapValueOfType<int>(json, r'version')!,
      );
    }
    return null;
  }

  static List<SharedRecordView> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <SharedRecordView>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = SharedRecordView.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, SharedRecordView> mapFromJson(dynamic json) {
    final map = <String, SharedRecordView>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = SharedRecordView.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of SharedRecordView-objects as value to a dart map
  static Map<String, List<SharedRecordView>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<SharedRecordView>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = SharedRecordView.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'author',
    'ct',
    'deleted',
    'id',
    'nonce',
    'revision',
    'signature',
    'version',
  };
}

