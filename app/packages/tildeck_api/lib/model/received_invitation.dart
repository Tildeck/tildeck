//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class ReceivedInvitation {
  /// Returns a new [ReceivedInvitation] instance.
  ReceivedInvitation({
    required this.accepted,
    required this.expiresAt,
    required this.id,
    required this.invitedBy,
    required this.teamId,
    required this.teamName,
  });

  bool accepted;

  DateTime expiresAt;

  String id;

  Inviter invitedBy;

  String teamId;

  String teamName;

  @override
  bool operator ==(Object other) => identical(this, other) || other is ReceivedInvitation &&
    other.accepted == accepted &&
    other.expiresAt == expiresAt &&
    other.id == id &&
    other.invitedBy == invitedBy &&
    other.teamId == teamId &&
    other.teamName == teamName;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (accepted.hashCode) +
    (expiresAt.hashCode) +
    (id.hashCode) +
    (invitedBy.hashCode) +
    (teamId.hashCode) +
    (teamName.hashCode);

  @override
  String toString() => 'ReceivedInvitation[accepted=$accepted, expiresAt=$expiresAt, id=$id, invitedBy=$invitedBy, teamId=$teamId, teamName=$teamName]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'accepted'] = this.accepted;
      json[r'expires_at'] = this.expiresAt.toUtc().toIso8601String();
      json[r'id'] = this.id;
      json[r'invited_by'] = this.invitedBy;
      json[r'team_id'] = this.teamId;
      json[r'team_name'] = this.teamName;
    return json;
  }

  /// Returns a new [ReceivedInvitation] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static ReceivedInvitation? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'accepted'), 'Required key "ReceivedInvitation[accepted]" is missing from JSON.');
        assert(json[r'accepted'] != null, 'Required key "ReceivedInvitation[accepted]" has a null value in JSON.');
        assert(json.containsKey(r'expires_at'), 'Required key "ReceivedInvitation[expires_at]" is missing from JSON.');
        assert(json[r'expires_at'] != null, 'Required key "ReceivedInvitation[expires_at]" has a null value in JSON.');
        assert(json.containsKey(r'id'), 'Required key "ReceivedInvitation[id]" is missing from JSON.');
        assert(json[r'id'] != null, 'Required key "ReceivedInvitation[id]" has a null value in JSON.');
        assert(json.containsKey(r'invited_by'), 'Required key "ReceivedInvitation[invited_by]" is missing from JSON.');
        assert(json[r'invited_by'] != null, 'Required key "ReceivedInvitation[invited_by]" has a null value in JSON.');
        assert(json.containsKey(r'team_id'), 'Required key "ReceivedInvitation[team_id]" is missing from JSON.');
        assert(json[r'team_id'] != null, 'Required key "ReceivedInvitation[team_id]" has a null value in JSON.');
        assert(json.containsKey(r'team_name'), 'Required key "ReceivedInvitation[team_name]" is missing from JSON.');
        assert(json[r'team_name'] != null, 'Required key "ReceivedInvitation[team_name]" has a null value in JSON.');
        return true;
      }());

      return ReceivedInvitation(
        accepted: mapValueOfType<bool>(json, r'accepted')!,
        expiresAt: mapDateTime(json, r'expires_at', r'')!,
        id: mapValueOfType<String>(json, r'id')!,
        invitedBy: Inviter.fromJson(json[r'invited_by'])!,
        teamId: mapValueOfType<String>(json, r'team_id')!,
        teamName: mapValueOfType<String>(json, r'team_name')!,
      );
    }
    return null;
  }

  static List<ReceivedInvitation> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <ReceivedInvitation>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = ReceivedInvitation.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, ReceivedInvitation> mapFromJson(dynamic json) {
    final map = <String, ReceivedInvitation>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = ReceivedInvitation.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of ReceivedInvitation-objects as value to a dart map
  static Map<String, List<ReceivedInvitation>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<ReceivedInvitation>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = ReceivedInvitation.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'accepted',
    'expires_at',
    'id',
    'invited_by',
    'team_id',
    'team_name',
  };
}

