//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class HostKeyRequest {
  /// Returns a new [HostKeyRequest] instance.
  HostKeyRequest({
    required this.host,
    required this.port,
  });

  String host;

  /// Minimum value: 1
  /// Maximum value: 65535
  int port;

  @override
  bool operator ==(Object other) => identical(this, other) || other is HostKeyRequest &&
    other.host == host &&
    other.port == port;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (host.hashCode) +
    (port.hashCode);

  @override
  String toString() => 'HostKeyRequest[host=$host, port=$port]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'host'] = this.host;
      json[r'port'] = this.port;
    return json;
  }

  /// Returns a new [HostKeyRequest] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static HostKeyRequest? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'host'), 'Required key "HostKeyRequest[host]" is missing from JSON.');
        assert(json[r'host'] != null, 'Required key "HostKeyRequest[host]" has a null value in JSON.');
        assert(json.containsKey(r'port'), 'Required key "HostKeyRequest[port]" is missing from JSON.');
        assert(json[r'port'] != null, 'Required key "HostKeyRequest[port]" has a null value in JSON.');
        return true;
      }());

      return HostKeyRequest(
        host: mapValueOfType<String>(json, r'host')!,
        port: mapValueOfType<int>(json, r'port')!,
      );
    }
    return null;
  }

  static List<HostKeyRequest> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <HostKeyRequest>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = HostKeyRequest.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, HostKeyRequest> mapFromJson(dynamic json) {
    final map = <String, HostKeyRequest>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = HostKeyRequest.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of HostKeyRequest-objects as value to a dart map
  static Map<String, List<HostKeyRequest>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<HostKeyRequest>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = HostKeyRequest.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'host',
    'port',
  };
}

