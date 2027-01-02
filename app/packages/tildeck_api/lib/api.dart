//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

library openapi.api;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:http/http.dart';
import 'package:intl/intl.dart';
import 'package:meta/meta.dart';

part 'api_client.dart';
part 'api_helper.dart';
part 'api_exception.dart';
part 'auth/authentication.dart';
part 'auth/api_key_auth.dart';
part 'auth/oauth.dart';
part 'auth/http_basic_auth.dart';
part 'auth/http_bearer_auth.dart';

part 'api/account_api.dart';
part 'api/backup_api.dart';
part 'api/health_api.dart';
part 'api/relay_api.dart';
part 'api/shared_vaults_api.dart';
part 'api/sync_api.dart';
part 'api/teams_api.dart';

part 'model/accepted.dart';
part 'model/access_notice.dart';
part 'model/account_view.dart';
part 'model/added_relay_agent.dart';
part 'model/approve_request.dart';
part 'model/backup_destination_change.dart';
part 'model/backup_destination_view.dart';
part 'model/backup_file_view.dart';
part 'model/backup_overview.dart';
part 'model/claim_request.dart';
part 'model/conflict.dart';
part 'model/deletion_request.dart';
part 'model/deletion_result.dart';
part 'model/destination_options.dart';
part 'model/device_info.dart';
part 'model/device_view.dart';
part 'model/email_change.dart';
part 'model/error_body.dart';
part 'model/error_code.dart';
part 'model/host_key_request.dart';
part 'model/host_key_view.dart';
part 'model/inviter.dart';
part 'model/kdf_params.dart';
part 'model/liveness.dart';
part 'model/member_keys_view.dart';
part 'model/model_sealed.dart';
part 'model/new_backup_destination.dart';
part 'model/new_event.dart';
part 'model/new_generation.dart';
part 'model/new_invitation.dart';
part 'model/new_member_keys.dart';
part 'model/new_notice.dart';
part 'model/new_password.dart';
part 'model/new_relay_agent.dart';
part 'model/new_shared_record.dart';
part 'model/password_change.dart';
part 'model/prelogin_request.dart';
part 'model/prelogin_response.dart';
part 'model/pull_response.dart';
part 'model/push_request.dart';
part 'model/push_response.dart';
part 'model/readiness.dart';
part 'model/received_invitation.dart';
part 'model/recovery_complete.dart';
part 'model/recovery_key_change.dart';
part 'model/recovery_start.dart';
part 'model/recovery_wrap.dart';
part 'model/register_request.dart';
part 'model/relay_agent_view.dart';
part 'model/sent_invitation.dart';
part 'model/server_info.dart';
part 'model/shared_accepted.dart';
part 'model/shared_conflict.dart';
part 'model/shared_pull.dart';
part 'model/shared_push.dart';
part 'model/shared_push_result.dart';
part 'model/shared_record_view.dart';
part 'model/shared_vault_cursor.dart';
part 'model/signed_event.dart';
part 'model/signed_in.dart';
part 'model/signed_out_devices.dart';
part 'model/signin_request.dart';
part 'model/signin_result.dart';
part 'model/stored_record.dart';
part 'model/sync_record.dart';
part 'model/team_page.dart';
part 'model/team_person.dart';
part 'model/team_summary.dart';
part 'model/teams_overview.dart';
part 'model/totp_code.dart';
part 'model/totp_enrollment.dart';
part 'model/vault_keys.dart';


/// An [ApiClient] instance that uses the default values obtained from
/// the OpenAPI specification file.
var defaultApiClient = ApiClient();

const _delimiters = {'csv': ',', 'ssv': ' ', 'tsv': '\t', 'pipes': '|'};
const _dateEpochMarker = 'epoch';
const _deepEquality = DeepCollectionEquality();
final _dateFormatter = DateFormat('yyyy-MM-dd');
final _regList = RegExp(r'^List<(.*)>$');
final _regSet = RegExp(r'^Set<(.*)>$');
final _regMap = RegExp(r'^Map<String,(.*)>$');

bool _isEpochMarker(String? pattern) => pattern == _dateEpochMarker || pattern == '/$_dateEpochMarker/';
