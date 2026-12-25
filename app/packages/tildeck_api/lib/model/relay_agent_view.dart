//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class RelayAgentView {
  /// Returns a new [RelayAgentView] instance.
  RelayAgentView({
    required this.createdAt,
    required this.id,
    required this.lastSeenAt,
    required this.name,
    required this.online,
  });

  DateTime createdAt;

  String id;

  DateTime? lastSeenAt;

  String name;

  /// The agent is connected to this server now
  bool online;

  @override
  bool operator ==(Object other) => identical(this, other) || other is RelayAgentView &&
    other.createdAt == createdAt &&
    other.id == id &&
    other.lastSeenAt == lastSeenAt &&
    other.name == name &&
    other.online == online;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (createdAt.hashCode) +
    (id.hashCode) +
    (lastSeenAt == null ? 0 : lastSeenAt!.hashCode) +
    (name.hashCode) +
    (online.hashCode);

  @override
  String toString() => 'RelayAgentView[createdAt=$createdAt, id=$id, lastSeenAt=$lastSeenAt, name=$name, online=$online]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'created_at'] = this.createdAt.toUtc().toIso8601String();
      json[r'id'] = this.id;
    if (this.lastSeenAt != null) {
      json[r'last_seen_at'] = this.lastSeenAt!.toUtc().toIso8601String();
    } else {
      json[r'last_seen_at'] = null;
    }
      json[r'name'] = this.name;
      json[r'online'] = this.online;
    return json;
  }

  /// Returns a new [RelayAgentView] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static RelayAgentView? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'created_at'), 'Required key "RelayAgentView[created_at]" is missing from JSON.');
        assert(json[r'created_at'] != null, 'Required key "RelayAgentView[created_at]" has a null value in JSON.');
        assert(json.containsKey(r'id'), 'Required key "RelayAgentView[id]" is missing from JSON.');
        assert(json[r'id'] != null, 'Required key "RelayAgentView[id]" has a null value in JSON.');
        assert(json.containsKey(r'last_seen_at'), 'Required key "RelayAgentView[last_seen_at]" is missing from JSON.');
        assert(json.containsKey(r'name'), 'Required key "RelayAgentView[name]" is missing from JSON.');
        assert(json[r'name'] != null, 'Required key "RelayAgentView[name]" has a null value in JSON.');
        assert(json.containsKey(r'online'), 'Required key "RelayAgentView[online]" is missing from JSON.');
        assert(json[r'online'] != null, 'Required key "RelayAgentView[online]" has a null value in JSON.');
        return true;
      }());

      return RelayAgentView(
        createdAt: mapDateTime(json, r'created_at', r'')!,
        id: mapValueOfType<String>(json, r'id')!,
        lastSeenAt: mapDateTime(json, r'last_seen_at', r''),
        name: mapValueOfType<String>(json, r'name')!,
        online: mapValueOfType<bool>(json, r'online')!,
      );
    }
    return null;
  }

  static List<RelayAgentView> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <RelayAgentView>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = RelayAgentView.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, RelayAgentView> mapFromJson(dynamic json) {
    final map = <String, RelayAgentView>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = RelayAgentView.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of RelayAgentView-objects as value to a dart map
  static Map<String, List<RelayAgentView>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<RelayAgentView>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = RelayAgentView.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'created_at',
    'id',
    'last_seen_at',
    'name',
    'online',
  };
}

