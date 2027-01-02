//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;


enum ErrorCode {
  databaseUnavailable._(r'database_unavailable'),
  unsupportedProtocol._(r'unsupported_protocol'),
  registrationClosed._(r'registration_closed'),
  registrationNeedsEmail._(r'registration_needs_email'),
  registrationInviteRequired._(r'registration_invite_required'),
  invalidInvite._(r'invalid_invite'),
  emailTaken._(r'email_taken'),
  invalidEmail._(r'invalid_email'),
  invalidCredentials._(r'invalid_credentials'),
  accountDisabled._(r'account_disabled'),
  unauthorized._(r'unauthorized'),
  accountDeletionScheduled._(r'account_deletion_scheduled'),
  deletionNotScheduled._(r'deletion_not_scheduled'),
  deletionDaysChanged._(r'deletion_days_changed'),
  devicePending._(r'device_pending'),
  deviceRevoked._(r'device_revoked'),
  deviceNotFound._(r'device_not_found'),
  invalidToken._(r'invalid_token'),
  wrongApprovalCode._(r'wrong_approval_code'),
  tokenExpired._(r'token_expired'),
  recoveryFailed._(r'recovery_failed'),
  totpRequired._(r'totp_required'),
  totpNotEnabled._(r'totp_not_enabled'),
  totpAlreadyEnabled._(r'totp_already_enabled'),
  totpSetupRequired._(r'totp_setup_required'),
  totpRequiredByServer._(r'totp_required_by_server'),
  rateLimited._(r'rate_limited'),
  invalidRequest._(r'invalid_request'),
  emailUnavailable._(r'email_unavailable'),
  emailNotVerified._(r'email_not_verified'),
  relayDisabled._(r'relay_disabled'),
  relayAgentNotFound._(r'relay_agent_not_found'),
  relayAgentOffline._(r'relay_agent_offline'),
  relayAddressNotAllowed._(r'relay_address_not_allowed'),
  relayAddressUnreachable._(r'relay_address_unreachable'),
  relayTooManyAgents._(r'relay_too_many_agents'),
  relayTooManyConnections._(r'relay_too_many_connections'),
  teamsDisabled._(r'teams_disabled'),
  teamNotFound._(r'team_not_found'),
  teamChanged._(r'team_changed'),
  teamEventRefused._(r'team_event_refused'),
  teamLimitReached._(r'team_limit_reached'),
  teamRoleRequired._(r'team_role_required'),
  teamMemberExists._(r'team_member_exists'),
  teamMemberNotFound._(r'team_member_not_found'),
  teamInvitationNotFound._(r'team_invitation_not_found'),
  teamLastOwner._(r'team_last_owner'),
  teamOwnerCannotLeave._(r'team_owner_cannot_leave'),
  memberKeysMissing._(r'member_keys_missing'),
  sharedVaultNotFound._(r'shared_vault_not_found'),
  sharedVaultChanged._(r'shared_vault_changed'),
  sharedVaultFull._(r'shared_vault_full'),
  backupsDisabled._(r'backups_disabled'),
  backupTooManyDestinations._(r'backup_too_many_destinations'),
  backupDestinationNotFound._(r'backup_destination_not_found'),
  backupFileMissing._(r'backup_file_missing'),
  backupUnreachable._(r'backup_unreachable'),
  backupSignInRefused._(r'backup_sign_in_refused'),
  backupCertificateRefused._(r'backup_certificate_refused'),
  backupHostKeyChanged._(r'backup_host_key_changed'),
  backupFailed._(r'backup_failed'),
  setupNotNeeded._(r'setup_not_needed'),
  invalidSetupToken._(r'invalid_setup_token'),
  invalidTotp._(r'invalid_totp'),
  csrfFailed._(r'csrf_failed'),
  settingLocked._(r'setting_locked'),
  smtpPasswordRequired._(r'smtp_password_required'),
  notFound._(r'not_found'),
  ;

  /// Instantiate a new enum with the provided value.
  const ErrorCode._(this._value);

  /// The underlying value of this enum member.
  final String _value;

  @override
  String toString() => _value;

  /// Encodes this enum as a value suitable for JSON.
  String toJson() => _value;

  /// Returns the instance of [ErrorCode] that was successfully decoded
  /// from the passed [value] on success, null otherwise.
  static ErrorCode? fromJson(dynamic value) => ErrorCodeTypeTransformer().decode(value);

  /// Returns a [List] containing instances of [ErrorCode]
  /// that were successfully decoded from the passed [JSON][json].
  static List<ErrorCode> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <ErrorCode>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = ErrorCode.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }
}

/// Transformation class that can [encode] an instance of [ErrorCode] to String,
/// and [decode] dynamic data back to [ErrorCode].
class ErrorCodeTypeTransformer {
  factory ErrorCodeTypeTransformer() => _instance ??= const ErrorCodeTypeTransformer._();

  const ErrorCodeTypeTransformer._();

  /// Encodes this enum as a value suitable for JSON.
  String encode(ErrorCode data) => data._value;

  /// Returns the instance of [ErrorCode] that was successfully decoded
  /// from the passed [data] value on success, null otherwise.
  ///
  /// If [allowNull] is true and the [dynamic value][data] cannot be decoded successfully,
  /// then null is returned. However, if [allowNull] is false and the [dynamic value][data]
  /// cannot be decoded successfully, then an [UnimplementedError] is thrown.
  ///
  /// The [allowNull] is very handy when an API changes and a new enum value is added or removed,
  /// and users are still using an old app with the old code.
  ErrorCode? decode(dynamic data, {bool allowNull = true}) {
    if (data is ErrorCode) {
      return data;
    }
    if (data != null) {
      switch (data) {
        case r'database_unavailable': return ErrorCode.databaseUnavailable;
        case r'unsupported_protocol': return ErrorCode.unsupportedProtocol;
        case r'registration_closed': return ErrorCode.registrationClosed;
        case r'registration_needs_email': return ErrorCode.registrationNeedsEmail;
        case r'registration_invite_required': return ErrorCode.registrationInviteRequired;
        case r'invalid_invite': return ErrorCode.invalidInvite;
        case r'email_taken': return ErrorCode.emailTaken;
        case r'invalid_email': return ErrorCode.invalidEmail;
        case r'invalid_credentials': return ErrorCode.invalidCredentials;
        case r'account_disabled': return ErrorCode.accountDisabled;
        case r'unauthorized': return ErrorCode.unauthorized;
        case r'account_deletion_scheduled': return ErrorCode.accountDeletionScheduled;
        case r'deletion_not_scheduled': return ErrorCode.deletionNotScheduled;
        case r'deletion_days_changed': return ErrorCode.deletionDaysChanged;
        case r'device_pending': return ErrorCode.devicePending;
        case r'device_revoked': return ErrorCode.deviceRevoked;
        case r'device_not_found': return ErrorCode.deviceNotFound;
        case r'invalid_token': return ErrorCode.invalidToken;
        case r'wrong_approval_code': return ErrorCode.wrongApprovalCode;
        case r'token_expired': return ErrorCode.tokenExpired;
        case r'recovery_failed': return ErrorCode.recoveryFailed;
        case r'totp_required': return ErrorCode.totpRequired;
        case r'totp_not_enabled': return ErrorCode.totpNotEnabled;
        case r'totp_already_enabled': return ErrorCode.totpAlreadyEnabled;
        case r'totp_setup_required': return ErrorCode.totpSetupRequired;
        case r'totp_required_by_server': return ErrorCode.totpRequiredByServer;
        case r'rate_limited': return ErrorCode.rateLimited;
        case r'invalid_request': return ErrorCode.invalidRequest;
        case r'email_unavailable': return ErrorCode.emailUnavailable;
        case r'email_not_verified': return ErrorCode.emailNotVerified;
        case r'relay_disabled': return ErrorCode.relayDisabled;
        case r'relay_agent_not_found': return ErrorCode.relayAgentNotFound;
        case r'relay_agent_offline': return ErrorCode.relayAgentOffline;
        case r'relay_address_not_allowed': return ErrorCode.relayAddressNotAllowed;
        case r'relay_address_unreachable': return ErrorCode.relayAddressUnreachable;
        case r'relay_too_many_agents': return ErrorCode.relayTooManyAgents;
        case r'relay_too_many_connections': return ErrorCode.relayTooManyConnections;
        case r'teams_disabled': return ErrorCode.teamsDisabled;
        case r'team_not_found': return ErrorCode.teamNotFound;
        case r'team_changed': return ErrorCode.teamChanged;
        case r'team_event_refused': return ErrorCode.teamEventRefused;
        case r'team_limit_reached': return ErrorCode.teamLimitReached;
        case r'team_role_required': return ErrorCode.teamRoleRequired;
        case r'team_member_exists': return ErrorCode.teamMemberExists;
        case r'team_member_not_found': return ErrorCode.teamMemberNotFound;
        case r'team_invitation_not_found': return ErrorCode.teamInvitationNotFound;
        case r'team_last_owner': return ErrorCode.teamLastOwner;
        case r'team_owner_cannot_leave': return ErrorCode.teamOwnerCannotLeave;
        case r'member_keys_missing': return ErrorCode.memberKeysMissing;
        case r'shared_vault_not_found': return ErrorCode.sharedVaultNotFound;
        case r'shared_vault_changed': return ErrorCode.sharedVaultChanged;
        case r'shared_vault_full': return ErrorCode.sharedVaultFull;
        case r'backups_disabled': return ErrorCode.backupsDisabled;
        case r'backup_too_many_destinations': return ErrorCode.backupTooManyDestinations;
        case r'backup_destination_not_found': return ErrorCode.backupDestinationNotFound;
        case r'backup_file_missing': return ErrorCode.backupFileMissing;
        case r'backup_unreachable': return ErrorCode.backupUnreachable;
        case r'backup_sign_in_refused': return ErrorCode.backupSignInRefused;
        case r'backup_certificate_refused': return ErrorCode.backupCertificateRefused;
        case r'backup_host_key_changed': return ErrorCode.backupHostKeyChanged;
        case r'backup_failed': return ErrorCode.backupFailed;
        case r'setup_not_needed': return ErrorCode.setupNotNeeded;
        case r'invalid_setup_token': return ErrorCode.invalidSetupToken;
        case r'invalid_totp': return ErrorCode.invalidTotp;
        case r'csrf_failed': return ErrorCode.csrfFailed;
        case r'setting_locked': return ErrorCode.settingLocked;
        case r'smtp_password_required': return ErrorCode.smtpPasswordRequired;
        case r'not_found': return ErrorCode.notFound;
        default:
          if (!allowNull) {
            throw ArgumentError('Unknown enum value to decode: $data');
          }
      }
    }
    return null;
  }

  /// The singleton instance of this transformer.
  static ErrorCodeTypeTransformer? _instance;
}

