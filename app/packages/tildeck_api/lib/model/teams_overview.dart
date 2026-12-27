//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class TeamsOverview {
  /// Returns a new [TeamsOverview] instance.
  TeamsOverview({
    this.received = const [],
    required this.restoreNumber,
    this.sent = const [],
    this.teams = const [],
  });

  List<ReceivedInvitation> received;

  /// Changes when the server was restored from a backup
  String restoreNumber;

  List<SentInvitation> sent;

  List<TeamSummary> teams;

  @override
  bool operator ==(Object other) => identical(this, other) || other is TeamsOverview &&
    _deepEquality.equals(other.received, received) &&
    other.restoreNumber == restoreNumber &&
    _deepEquality.equals(other.sent, sent) &&
    _deepEquality.equals(other.teams, teams);

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (received.hashCode) +
    (restoreNumber.hashCode) +
    (sent.hashCode) +
    (teams.hashCode);

  @override
  String toString() => 'TeamsOverview[received=$received, restoreNumber=$restoreNumber, sent=$sent, teams=$teams]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'received'] = this.received;
      json[r'restore_number'] = this.restoreNumber;
      json[r'sent'] = this.sent;
      json[r'teams'] = this.teams;
    return json;
  }

  /// Returns a new [TeamsOverview] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static TeamsOverview? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'received'), 'Required key "TeamsOverview[received]" is missing from JSON.');
        assert(json[r'received'] != null, 'Required key "TeamsOverview[received]" has a null value in JSON.');
        assert(json.containsKey(r'restore_number'), 'Required key "TeamsOverview[restore_number]" is missing from JSON.');
        assert(json[r'restore_number'] != null, 'Required key "TeamsOverview[restore_number]" has a null value in JSON.');
        assert(json.containsKey(r'sent'), 'Required key "TeamsOverview[sent]" is missing from JSON.');
        assert(json[r'sent'] != null, 'Required key "TeamsOverview[sent]" has a null value in JSON.');
        assert(json.containsKey(r'teams'), 'Required key "TeamsOverview[teams]" is missing from JSON.');
        assert(json[r'teams'] != null, 'Required key "TeamsOverview[teams]" has a null value in JSON.');
        return true;
      }());

      return TeamsOverview(
        received: ReceivedInvitation.listFromJson(json[r'received']),
        restoreNumber: mapValueOfType<String>(json, r'restore_number')!,
        sent: SentInvitation.listFromJson(json[r'sent']),
        teams: TeamSummary.listFromJson(json[r'teams']),
      );
    }
    return null;
  }

  static List<TeamsOverview> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <TeamsOverview>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = TeamsOverview.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, TeamsOverview> mapFromJson(dynamic json) {
    final map = <String, TeamsOverview>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = TeamsOverview.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of TeamsOverview-objects as value to a dart map
  static Map<String, List<TeamsOverview>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<TeamsOverview>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = TeamsOverview.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'received',
    'restore_number',
    'sent',
    'teams',
  };
}

