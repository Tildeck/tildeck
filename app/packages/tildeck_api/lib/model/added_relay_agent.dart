//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class AddedRelayAgent {
  /// Returns a new [AddedRelayAgent] instance.
  AddedRelayAgent({
    required this.agent,
    required this.token,
  });

  RelayAgentView agent;

  /// Shown this once; the server keeps only a hash of it
  String token;

  @override
  bool operator ==(Object other) => identical(this, other) || other is AddedRelayAgent &&
    other.agent == agent &&
    other.token == token;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (agent.hashCode) +
    (token.hashCode);

  @override
  String toString() => 'AddedRelayAgent[agent=$agent, token=$token]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'agent'] = this.agent;
      json[r'token'] = this.token;
    return json;
  }

  /// Returns a new [AddedRelayAgent] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static AddedRelayAgent? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'agent'), 'Required key "AddedRelayAgent[agent]" is missing from JSON.');
        assert(json[r'agent'] != null, 'Required key "AddedRelayAgent[agent]" has a null value in JSON.');
        assert(json.containsKey(r'token'), 'Required key "AddedRelayAgent[token]" is missing from JSON.');
        assert(json[r'token'] != null, 'Required key "AddedRelayAgent[token]" has a null value in JSON.');
        return true;
      }());

      return AddedRelayAgent(
        agent: RelayAgentView.fromJson(json[r'agent'])!,
        token: mapValueOfType<String>(json, r'token')!,
      );
    }
    return null;
  }

  static List<AddedRelayAgent> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <AddedRelayAgent>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = AddedRelayAgent.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, AddedRelayAgent> mapFromJson(dynamic json) {
    final map = <String, AddedRelayAgent>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = AddedRelayAgent.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of AddedRelayAgent-objects as value to a dart map
  static Map<String, List<AddedRelayAgent>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<AddedRelayAgent>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = AddedRelayAgent.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'agent',
    'token',
  };
}

