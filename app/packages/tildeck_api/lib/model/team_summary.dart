//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class TeamSummary {
  /// Returns a new [TeamSummary] instance.
  TeamSummary({
    required this.head,
    this.notices = const [],
    required this.number,
    this.people = const [],
    required this.teamId,
    this.vaults = const [],
  });

  /// The hash of that event
  String head;

  /// Access that ends once someone gives the vault a new key
  List<AccessNotice> notices;

  /// The number of the newest event the account may read
  int number;

  List<TeamPerson> people;

  String teamId;

  List<SharedVaultCursor> vaults;

  @override
  bool operator ==(Object other) => identical(this, other) || other is TeamSummary &&
    other.head == head &&
    _deepEquality.equals(other.notices, notices) &&
    other.number == number &&
    _deepEquality.equals(other.people, people) &&
    other.teamId == teamId &&
    _deepEquality.equals(other.vaults, vaults);

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (head.hashCode) +
    (notices.hashCode) +
    (number.hashCode) +
    (people.hashCode) +
    (teamId.hashCode) +
    (vaults.hashCode);

  @override
  String toString() => 'TeamSummary[head=$head, notices=$notices, number=$number, people=$people, teamId=$teamId, vaults=$vaults]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'head'] = this.head;
      json[r'notices'] = this.notices;
      json[r'number'] = this.number;
      json[r'people'] = this.people;
      json[r'team_id'] = this.teamId;
      json[r'vaults'] = this.vaults;
    return json;
  }

  /// Returns a new [TeamSummary] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static TeamSummary? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'head'), 'Required key "TeamSummary[head]" is missing from JSON.');
        assert(json[r'head'] != null, 'Required key "TeamSummary[head]" has a null value in JSON.');
        assert(json.containsKey(r'notices'), 'Required key "TeamSummary[notices]" is missing from JSON.');
        assert(json[r'notices'] != null, 'Required key "TeamSummary[notices]" has a null value in JSON.');
        assert(json.containsKey(r'number'), 'Required key "TeamSummary[number]" is missing from JSON.');
        assert(json[r'number'] != null, 'Required key "TeamSummary[number]" has a null value in JSON.');
        assert(json.containsKey(r'people'), 'Required key "TeamSummary[people]" is missing from JSON.');
        assert(json[r'people'] != null, 'Required key "TeamSummary[people]" has a null value in JSON.');
        assert(json.containsKey(r'team_id'), 'Required key "TeamSummary[team_id]" is missing from JSON.');
        assert(json[r'team_id'] != null, 'Required key "TeamSummary[team_id]" has a null value in JSON.');
        assert(json.containsKey(r'vaults'), 'Required key "TeamSummary[vaults]" is missing from JSON.');
        assert(json[r'vaults'] != null, 'Required key "TeamSummary[vaults]" has a null value in JSON.');
        return true;
      }());

      return TeamSummary(
        head: mapValueOfType<String>(json, r'head')!,
        notices: AccessNotice.listFromJson(json[r'notices']),
        number: mapValueOfType<int>(json, r'number')!,
        people: TeamPerson.listFromJson(json[r'people']),
        teamId: mapValueOfType<String>(json, r'team_id')!,
        vaults: SharedVaultCursor.listFromJson(json[r'vaults']),
      );
    }
    return null;
  }

  static List<TeamSummary> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <TeamSummary>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = TeamSummary.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, TeamSummary> mapFromJson(dynamic json) {
    final map = <String, TeamSummary>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = TeamSummary.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of TeamSummary-objects as value to a dart map
  static Map<String, List<TeamSummary>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<TeamSummary>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = TeamSummary.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'head',
    'notices',
    'number',
    'people',
    'team_id',
    'vaults',
  };
}

