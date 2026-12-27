//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class TeamPage {
  /// Returns a new [TeamPage] instance.
  TeamPage({
    this.events = const [],
    required this.number,
  });

  List<SignedEvent> events;

  int number;

  @override
  bool operator ==(Object other) => identical(this, other) || other is TeamPage &&
    _deepEquality.equals(other.events, events) &&
    other.number == number;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (events.hashCode) +
    (number.hashCode);

  @override
  String toString() => 'TeamPage[events=$events, number=$number]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'events'] = this.events;
      json[r'number'] = this.number;
    return json;
  }

  /// Returns a new [TeamPage] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static TeamPage? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'events'), 'Required key "TeamPage[events]" is missing from JSON.');
        assert(json[r'events'] != null, 'Required key "TeamPage[events]" has a null value in JSON.');
        assert(json.containsKey(r'number'), 'Required key "TeamPage[number]" is missing from JSON.');
        assert(json[r'number'] != null, 'Required key "TeamPage[number]" has a null value in JSON.');
        return true;
      }());

      return TeamPage(
        events: SignedEvent.listFromJson(json[r'events']),
        number: mapValueOfType<int>(json, r'number')!,
      );
    }
    return null;
  }

  static List<TeamPage> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <TeamPage>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = TeamPage.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, TeamPage> mapFromJson(dynamic json) {
    final map = <String, TeamPage>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = TeamPage.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of TeamPage-objects as value to a dart map
  static Map<String, List<TeamPage>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<TeamPage>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = TeamPage.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'events',
    'number',
  };
}

