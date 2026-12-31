//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class AccountView {
  /// Returns a new [AccountView] instance.
  AccountView({
    this.approvalCodeRequired = false,
    this.deletionDays = 0,
    this.devices = const [],
    required this.email,
    this.emailChangeAvailable = false,
    required this.emailVerified,
    required this.locale,
    this.pendingEmail,
    this.relayAgentsAvailable = false,
    this.teamsAvailable = false,
    required this.totpEnabled,
    this.totpRequired = false,
    this.totpRequiredFrom,
  });

  /// Approving a device needs the code that it shows
  bool approvalCodeRequired;

  /// Days a deleted account can be restored; 0 erases at once
  int deletionDays;

  List<DeviceView> devices;

  String email;

  /// This server can send the confirmation link
  bool emailChangeAvailable;

  bool emailVerified;

  String locale;

  /// A new address waiting to be confirmed
  String? pendingEmail;

  /// This server lets accounts use relay agents
  bool relayAgentsAvailable;

  /// This server lets accounts use teams
  bool teamsAvailable;

  bool totpEnabled;

  /// This server requires two-factor sign-in
  bool totpRequired;

  /// When this device stops syncing unless two-factor sign-in is turned on; absent when it is on
  DateTime? totpRequiredFrom;

  @override
  bool operator ==(Object other) => identical(this, other) || other is AccountView &&
    other.approvalCodeRequired == approvalCodeRequired &&
    other.deletionDays == deletionDays &&
    _deepEquality.equals(other.devices, devices) &&
    other.email == email &&
    other.emailChangeAvailable == emailChangeAvailable &&
    other.emailVerified == emailVerified &&
    other.locale == locale &&
    other.pendingEmail == pendingEmail &&
    other.relayAgentsAvailable == relayAgentsAvailable &&
    other.teamsAvailable == teamsAvailable &&
    other.totpEnabled == totpEnabled &&
    other.totpRequired == totpRequired &&
    other.totpRequiredFrom == totpRequiredFrom;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (approvalCodeRequired.hashCode) +
    (deletionDays.hashCode) +
    (devices.hashCode) +
    (email.hashCode) +
    (emailChangeAvailable.hashCode) +
    (emailVerified.hashCode) +
    (locale.hashCode) +
    (pendingEmail == null ? 0 : pendingEmail!.hashCode) +
    (relayAgentsAvailable.hashCode) +
    (teamsAvailable.hashCode) +
    (totpEnabled.hashCode) +
    (totpRequired.hashCode) +
    (totpRequiredFrom == null ? 0 : totpRequiredFrom!.hashCode);

  @override
  String toString() => 'AccountView[approvalCodeRequired=$approvalCodeRequired, deletionDays=$deletionDays, devices=$devices, email=$email, emailChangeAvailable=$emailChangeAvailable, emailVerified=$emailVerified, locale=$locale, pendingEmail=$pendingEmail, relayAgentsAvailable=$relayAgentsAvailable, teamsAvailable=$teamsAvailable, totpEnabled=$totpEnabled, totpRequired=$totpRequired, totpRequiredFrom=$totpRequiredFrom]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'approval_code_required'] = this.approvalCodeRequired;
      json[r'deletion_days'] = this.deletionDays;
      json[r'devices'] = this.devices;
      json[r'email'] = this.email;
      json[r'email_change_available'] = this.emailChangeAvailable;
      json[r'email_verified'] = this.emailVerified;
      json[r'locale'] = this.locale;
    if (this.pendingEmail != null) {
      json[r'pending_email'] = this.pendingEmail;
    } else {
      json[r'pending_email'] = null;
    }
      json[r'relay_agents_available'] = this.relayAgentsAvailable;
      json[r'teams_available'] = this.teamsAvailable;
      json[r'totp_enabled'] = this.totpEnabled;
      json[r'totp_required'] = this.totpRequired;
    if (this.totpRequiredFrom != null) {
      json[r'totp_required_from'] = this.totpRequiredFrom!.toUtc().toIso8601String();
    } else {
      json[r'totp_required_from'] = null;
    }
    return json;
  }

  /// Returns a new [AccountView] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static AccountView? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'devices'), 'Required key "AccountView[devices]" is missing from JSON.');
        assert(json[r'devices'] != null, 'Required key "AccountView[devices]" has a null value in JSON.');
        assert(json.containsKey(r'email'), 'Required key "AccountView[email]" is missing from JSON.');
        assert(json[r'email'] != null, 'Required key "AccountView[email]" has a null value in JSON.');
        assert(json.containsKey(r'email_verified'), 'Required key "AccountView[email_verified]" is missing from JSON.');
        assert(json[r'email_verified'] != null, 'Required key "AccountView[email_verified]" has a null value in JSON.');
        assert(json.containsKey(r'locale'), 'Required key "AccountView[locale]" is missing from JSON.');
        assert(json[r'locale'] != null, 'Required key "AccountView[locale]" has a null value in JSON.');
        assert(json.containsKey(r'totp_enabled'), 'Required key "AccountView[totp_enabled]" is missing from JSON.');
        assert(json[r'totp_enabled'] != null, 'Required key "AccountView[totp_enabled]" has a null value in JSON.');
        return true;
      }());

      return AccountView(
        approvalCodeRequired: mapValueOfType<bool>(json, r'approval_code_required') ?? false,
        deletionDays: mapValueOfType<int>(json, r'deletion_days') ?? 0,
        devices: DeviceView.listFromJson(json[r'devices']),
        email: mapValueOfType<String>(json, r'email')!,
        emailChangeAvailable: mapValueOfType<bool>(json, r'email_change_available') ?? false,
        emailVerified: mapValueOfType<bool>(json, r'email_verified')!,
        locale: mapValueOfType<String>(json, r'locale')!,
        pendingEmail: mapValueOfType<String>(json, r'pending_email'),
        relayAgentsAvailable: mapValueOfType<bool>(json, r'relay_agents_available') ?? false,
        teamsAvailable: mapValueOfType<bool>(json, r'teams_available') ?? false,
        totpEnabled: mapValueOfType<bool>(json, r'totp_enabled')!,
        totpRequired: mapValueOfType<bool>(json, r'totp_required') ?? false,
        totpRequiredFrom: mapDateTime(json, r'totp_required_from', r''),
      );
    }
    return null;
  }

  static List<AccountView> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <AccountView>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = AccountView.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, AccountView> mapFromJson(dynamic json) {
    final map = <String, AccountView>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = AccountView.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of AccountView-objects as value to a dart map
  static Map<String, List<AccountView>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<AccountView>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = AccountView.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'devices',
    'email',
    'email_verified',
    'locale',
    'totp_enabled',
  };
}

