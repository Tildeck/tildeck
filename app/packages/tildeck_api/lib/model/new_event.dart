//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class NewEvent {
  /// Returns a new [NewEvent] instance.
  NewEvent({
    required this.event,
    this.sealedKeys = const {},
    required this.signature,
  });

  String event;

  /// With an event that creates or sets a shared vault: its key, sealed to everyone it newly names
  Map<String, String> sealedKeys;

  String signature;

  @override
  bool operator ==(Object other) => identical(this, other) || other is NewEvent &&
    other.event == event &&
    _deepEquality.equals(other.sealedKeys, sealedKeys) &&
    other.signature == signature;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (event.hashCode) +
    (sealedKeys.hashCode) +
    (signature.hashCode);

  @override
  String toString() => 'NewEvent[event=$event, sealedKeys=$sealedKeys, signature=$signature]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'event'] = this.event;
      json[r'sealed_keys'] = this.sealedKeys;
      json[r'signature'] = this.signature;
    return json;
  }

  /// Returns a new [NewEvent] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static NewEvent? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'event'), 'Required key "NewEvent[event]" is missing from JSON.');
        assert(json[r'event'] != null, 'Required key "NewEvent[event]" has a null value in JSON.');
        assert(json.containsKey(r'signature'), 'Required key "NewEvent[signature]" is missing from JSON.');
        assert(json[r'signature'] != null, 'Required key "NewEvent[signature]" has a null value in JSON.');
        return true;
      }());

      return NewEvent(
        event: mapValueOfType<String>(json, r'event')!,
        sealedKeys: mapCastOfType<String, String>(json, r'sealed_keys') ?? const {},
        signature: mapValueOfType<String>(json, r'signature')!,
      );
    }
    return null;
  }

  static List<NewEvent> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <NewEvent>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = NewEvent.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, NewEvent> mapFromJson(dynamic json) {
    final map = <String, NewEvent>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = NewEvent.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of NewEvent-objects as value to a dart map
  static Map<String, List<NewEvent>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<NewEvent>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = NewEvent.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'event',
    'signature',
  };
}

