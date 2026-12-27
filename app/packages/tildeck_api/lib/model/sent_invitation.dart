//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class SentInvitation {
  /// Returns a new [SentInvitation] instance.
  SentInvitation({
    required this.acceptedBy,
    required this.email,
    required this.expiresAt,
    required this.id,
    required this.teamId,
  });

  MemberKeysView? acceptedBy;

  String email;

  DateTime expiresAt;

  String id;

  String teamId;

  @override
  bool operator ==(Object other) => identical(this, other) || other is SentInvitation &&
    other.acceptedBy == acceptedBy &&
    other.email == email &&
    other.expiresAt == expiresAt &&
    other.id == id &&
    other.teamId == teamId;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (acceptedBy == null ? 0 : acceptedBy!.hashCode) +
    (email.hashCode) +
    (expiresAt.hashCode) +
    (id.hashCode) +
    (teamId.hashCode);

  @override
  String toString() => 'SentInvitation[acceptedBy=$acceptedBy, email=$email, expiresAt=$expiresAt, id=$id, teamId=$teamId]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
    if (this.acceptedBy != null) {
      json[r'accepted_by'] = this.acceptedBy;
    } else {
      json[r'accepted_by'] = null;
    }
      json[r'email'] = this.email;
      json[r'expires_at'] = this.expiresAt.toUtc().toIso8601String();
      json[r'id'] = this.id;
      json[r'team_id'] = this.teamId;
    return json;
  }

  /// Returns a new [SentInvitation] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static SentInvitation? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'accepted_by'), 'Required key "SentInvitation[accepted_by]" is missing from JSON.');
        assert(json.containsKey(r'email'), 'Required key "SentInvitation[email]" is missing from JSON.');
        assert(json[r'email'] != null, 'Required key "SentInvitation[email]" has a null value in JSON.');
        assert(json.containsKey(r'expires_at'), 'Required key "SentInvitation[expires_at]" is missing from JSON.');
        assert(json[r'expires_at'] != null, 'Required key "SentInvitation[expires_at]" has a null value in JSON.');
        assert(json.containsKey(r'id'), 'Required key "SentInvitation[id]" is missing from JSON.');
        assert(json[r'id'] != null, 'Required key "SentInvitation[id]" has a null value in JSON.');
        assert(json.containsKey(r'team_id'), 'Required key "SentInvitation[team_id]" is missing from JSON.');
        assert(json[r'team_id'] != null, 'Required key "SentInvitation[team_id]" has a null value in JSON.');
        return true;
      }());

      return SentInvitation(
        acceptedBy: MemberKeysView.fromJson(json[r'accepted_by']),
        email: mapValueOfType<String>(json, r'email')!,
        expiresAt: mapDateTime(json, r'expires_at', r'')!,
        id: mapValueOfType<String>(json, r'id')!,
        teamId: mapValueOfType<String>(json, r'team_id')!,
      );
    }
    return null;
  }

  static List<SentInvitation> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <SentInvitation>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = SentInvitation.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, SentInvitation> mapFromJson(dynamic json) {
    final map = <String, SentInvitation>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = SentInvitation.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of SentInvitation-objects as value to a dart map
  static Map<String, List<SentInvitation>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<SentInvitation>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = SentInvitation.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'accepted_by',
    'email',
    'expires_at',
    'id',
    'team_id',
  };
}

