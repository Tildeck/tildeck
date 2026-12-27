//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class SignedEvent {
  /// Returns a new [SignedEvent] instance.
  SignedEvent({
    required this.event,
    required this.signature,
  });

  /// The exact bytes that were signed, in base64
  String event;

  String signature;

  @override
  bool operator ==(Object other) => identical(this, other) || other is SignedEvent &&
    other.event == event &&
    other.signature == signature;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (event.hashCode) +
    (signature.hashCode);

  @override
  String toString() => 'SignedEvent[event=$event, signature=$signature]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'event'] = this.event;
      json[r'signature'] = this.signature;
    return json;
  }

  /// Returns a new [SignedEvent] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static SignedEvent? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'event'), 'Required key "SignedEvent[event]" is missing from JSON.');
        assert(json[r'event'] != null, 'Required key "SignedEvent[event]" has a null value in JSON.');
        assert(json.containsKey(r'signature'), 'Required key "SignedEvent[signature]" is missing from JSON.');
        assert(json[r'signature'] != null, 'Required key "SignedEvent[signature]" has a null value in JSON.');
        return true;
      }());

      return SignedEvent(
        event: mapValueOfType<String>(json, r'event')!,
        signature: mapValueOfType<String>(json, r'signature')!,
      );
    }
    return null;
  }

  static List<SignedEvent> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <SignedEvent>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = SignedEvent.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, SignedEvent> mapFromJson(dynamic json) {
    final map = <String, SignedEvent>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = SignedEvent.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of SignedEvent-objects as value to a dart map
  static Map<String, List<SignedEvent>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<SignedEvent>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = SignedEvent.listFromJson(entry.value, growable: growable,);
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

