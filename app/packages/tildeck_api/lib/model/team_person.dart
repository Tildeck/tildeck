//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class TeamPerson {
  /// Returns a new [TeamPerson] instance.
  TeamPerson({
    required this.accountId,
    required this.email,
    required this.state,
  });

  String accountId;

  /// Absent when the account was deleted
  String? email;

  /// An account that an administrator cut off from the team is also given as left
  TeamPersonStateEnum state;

  @override
  bool operator ==(Object other) => identical(this, other) || other is TeamPerson &&
    other.accountId == accountId &&
    other.email == email &&
    other.state == state;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (accountId.hashCode) +
    (email == null ? 0 : email!.hashCode) +
    (state.hashCode);

  @override
  String toString() => 'TeamPerson[accountId=$accountId, email=$email, state=$state]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'account_id'] = this.accountId;
    if (this.email != null) {
      json[r'email'] = this.email;
    } else {
      json[r'email'] = null;
    }
      json[r'state'] = this.state;
    return json;
  }

  /// Returns a new [TeamPerson] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static TeamPerson? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'account_id'), 'Required key "TeamPerson[account_id]" is missing from JSON.');
        assert(json[r'account_id'] != null, 'Required key "TeamPerson[account_id]" has a null value in JSON.');
        assert(json.containsKey(r'email'), 'Required key "TeamPerson[email]" is missing from JSON.');
        assert(json.containsKey(r'state'), 'Required key "TeamPerson[state]" is missing from JSON.');
        assert(json[r'state'] != null, 'Required key "TeamPerson[state]" has a null value in JSON.');
        return true;
      }());

      return TeamPerson(
        accountId: mapValueOfType<String>(json, r'account_id')!,
        email: mapValueOfType<String>(json, r'email'),
        state: TeamPersonStateEnum.fromJson(json[r'state'])!,
      );
    }
    return null;
  }

  static List<TeamPerson> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <TeamPerson>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = TeamPerson.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, TeamPerson> mapFromJson(dynamic json) {
    final map = <String, TeamPerson>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = TeamPerson.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of TeamPerson-objects as value to a dart map
  static Map<String, List<TeamPerson>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<TeamPerson>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = TeamPerson.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'account_id',
    'email',
    'state',
  };
}

/// An account that an administrator cut off from the team is also given as left
enum TeamPersonStateEnum {
  active._(r'active'),
  disabled._(r'disabled'),
  deleted._(r'deleted'),
  left._(r'left'),
  ;

  /// Instantiate a new enum with the provided value.
  const TeamPersonStateEnum._(this._value);

  /// The underlying value of this enum member.
  final String _value;

  @override
  String toString() => _value;

  /// Encodes this enum as a value suitable for JSON.
  String toJson() => _value;

  /// Returns the instance of [TeamPersonStateEnum] that was successfully decoded
  /// from the passed [value] on success, null otherwise.
  static TeamPersonStateEnum? fromJson(dynamic value) => TeamPersonStateEnumTypeTransformer().decode(value);

  /// Returns a [List] containing instances of [TeamPersonStateEnum]
  /// that were successfully decoded from the passed [JSON][json].
  static List<TeamPersonStateEnum> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <TeamPersonStateEnum>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = TeamPersonStateEnum.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }
}

/// Transformation class that can [encode] an instance of [TeamPersonStateEnum] to String,
/// and [decode] dynamic data back to [TeamPersonStateEnum].
class TeamPersonStateEnumTypeTransformer {
  factory TeamPersonStateEnumTypeTransformer() => _instance ??= const TeamPersonStateEnumTypeTransformer._();

  const TeamPersonStateEnumTypeTransformer._();

  String encode(TeamPersonStateEnum data) => data._value;

  /// Returns the instance of [TeamPersonStateEnum] that was successfully decoded
  /// from the passed [data] value on success, null otherwise.
  ///
  /// If [allowNull] is true and the [dynamic value][data] cannot be decoded successfully,
  /// then null is returned. However, if [allowNull] is false and the [dynamic value][data]
  /// cannot be decoded successfully, then an [UnimplementedError] is thrown.
  ///
  /// The [allowNull] is very handy when an API changes and a new enum value is added or removed,
  /// and users are still using an old app with the old code.
  TeamPersonStateEnum? decode(dynamic data, {bool allowNull = true}) {
    if (data is TeamPersonStateEnum) {
      return data;
    }
    if (data != null) {
      switch (data) {
        case r'active': return TeamPersonStateEnum.active;
        case r'disabled': return TeamPersonStateEnum.disabled;
        case r'deleted': return TeamPersonStateEnum.deleted;
        case r'left': return TeamPersonStateEnum.left;
        default:
          if (!allowNull) {
            throw ArgumentError('Unknown enum value to decode: $data');
          }
      }
    }
    return null;
  }

  /// The singleton instance of this transformer.
  static TeamPersonStateEnumTypeTransformer? _instance;
}


