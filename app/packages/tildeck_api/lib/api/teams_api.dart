//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;


class TeamsApi {
  TeamsApi([ApiClient? apiClient]) : apiClient = apiClient ?? defaultApiClient;

  final ApiClient apiClient;

  /// Accept an invitation; the person who sent it then adds the account
  ///
  /// Note: This method returns the HTTP [Response].
  ///
  /// Parameters:
  ///
  /// * [String] invitationId (required):
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<Response> acceptTeamInvitationWithHttpInfo(String invitationId, { int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    // ignore: prefer_const_declarations
    final path = r'/api/teams/invitations/{invitation_id}/accept'
      .replaceAll('{invitation_id}', invitationId);

    // ignore: prefer_final_locals
    Object? postBody;

    final queryParams = <QueryParam>[];
    final headerParams = <String, String>{};
    final formParams = <String, String>{};

    if (tildeckProtocol != null) {
      headerParams[r'Tildeck-Protocol'] = parameterToString(tildeckProtocol);
    }
    if (authorization != null) {
      headerParams[r'authorization'] = parameterToString(authorization);
    }

    const contentTypes = <String>[];


    return apiClient.invokeAPI(
      path,
      'POST',
      queryParams,
      postBody,
      headerParams,
      formParams,
      contentTypes.isEmpty ? null : contentTypes.first,
      abortTrigger: abortTrigger,
    );
  }

  /// Accept an invitation; the person who sent it then adds the account
  ///
  /// Parameters:
  ///
  /// * [String] invitationId (required):
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<void> acceptTeamInvitation(String invitationId, { int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    final response = await acceptTeamInvitationWithHttpInfo(invitationId, tildeckProtocol: tildeckProtocol, authorization: authorization, abortTrigger: abortTrigger,);
    if (response.statusCode >= HttpStatus.badRequest) {
      throw ApiException(response.statusCode, await _decodeBodyBytes(response));
    }
  }

  /// Say that a member loses a shared vault or becomes a reader, before the vault gets a new key
  ///
  /// From then on the server takes nothing more from that member for the vault. It has no effect on an owner.
  ///
  /// Note: This method returns the HTTP [Response].
  ///
  /// Parameters:
  ///
  /// * [String] teamId (required):
  ///   The team's id in base64url without padding
  ///
  /// * [String] vaultId (required):
  ///
  /// * [String] accountId (required):
  ///
  /// * [NewNotice] newNotice (required):
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<Response> announceEndOfAccessWithHttpInfo(String teamId, String vaultId, String accountId, NewNotice newNotice, { int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    // ignore: prefer_const_declarations
    final path = r'/api/teams/{team_id}/vaults/{vault_id}/notices/{account_id}'
      .replaceAll('{team_id}', teamId)
      .replaceAll('{vault_id}', vaultId)
      .replaceAll('{account_id}', accountId);

    // ignore: prefer_final_locals
    Object? postBody = newNotice;

    final queryParams = <QueryParam>[];
    final headerParams = <String, String>{};
    final formParams = <String, String>{};

    if (tildeckProtocol != null) {
      headerParams[r'Tildeck-Protocol'] = parameterToString(tildeckProtocol);
    }
    if (authorization != null) {
      headerParams[r'authorization'] = parameterToString(authorization);
    }

    const contentTypes = <String>['application/json'];


    return apiClient.invokeAPI(
      path,
      'PUT',
      queryParams,
      postBody,
      headerParams,
      formParams,
      contentTypes.isEmpty ? null : contentTypes.first,
      abortTrigger: abortTrigger,
    );
  }

  /// Say that a member loses a shared vault or becomes a reader, before the vault gets a new key
  ///
  /// From then on the server takes nothing more from that member for the vault. It has no effect on an owner.
  ///
  /// Parameters:
  ///
  /// * [String] teamId (required):
  ///   The team's id in base64url without padding
  ///
  /// * [String] vaultId (required):
  ///
  /// * [String] accountId (required):
  ///
  /// * [NewNotice] newNotice (required):
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<void> announceEndOfAccess(String teamId, String vaultId, String accountId, NewNotice newNotice, { int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    final response = await announceEndOfAccessWithHttpInfo(teamId, vaultId, accountId, newNotice, tildeckProtocol: tildeckProtocol, authorization: authorization, abortTrigger: abortTrigger,);
    if (response.statusCode >= HttpStatus.badRequest) {
      throw ApiException(response.statusCode, await _decodeBodyBytes(response));
    }
  }

  /// Add the next signed event to a team
  ///
  /// An event that is already in the list is accepted again, so a request whose answer was lost can be sent once more.
  ///
  /// Note: This method returns the HTTP [Response].
  ///
  /// Parameters:
  ///
  /// * [String] teamId (required):
  ///   The team's id in base64url without padding
  ///
  /// * [NewEvent] newEvent (required):
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<Response> changeTeamWithHttpInfo(String teamId, NewEvent newEvent, { int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    // ignore: prefer_const_declarations
    final path = r'/api/teams/{team_id}/events'
      .replaceAll('{team_id}', teamId);

    // ignore: prefer_final_locals
    Object? postBody = newEvent;

    final queryParams = <QueryParam>[];
    final headerParams = <String, String>{};
    final formParams = <String, String>{};

    if (tildeckProtocol != null) {
      headerParams[r'Tildeck-Protocol'] = parameterToString(tildeckProtocol);
    }
    if (authorization != null) {
      headerParams[r'authorization'] = parameterToString(authorization);
    }

    const contentTypes = <String>['application/json'];


    return apiClient.invokeAPI(
      path,
      'POST',
      queryParams,
      postBody,
      headerParams,
      formParams,
      contentTypes.isEmpty ? null : contentTypes.first,
      abortTrigger: abortTrigger,
    );
  }

  /// Add the next signed event to a team
  ///
  /// An event that is already in the list is accepted again, so a request whose answer was lost can be sent once more.
  ///
  /// Parameters:
  ///
  /// * [String] teamId (required):
  ///   The team's id in base64url without padding
  ///
  /// * [NewEvent] newEvent (required):
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<void> changeTeam(String teamId, NewEvent newEvent, { int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    final response = await changeTeamWithHttpInfo(teamId, newEvent, tildeckProtocol: tildeckProtocol, authorization: authorization, abortTrigger: abortTrigger,);
    if (response.statusCode >= HttpStatus.badRequest) {
      throw ApiException(response.statusCode, await _decodeBodyBytes(response));
    }
  }

  /// Create a team with its first event
  ///
  /// Note: This method returns the HTTP [Response].
  ///
  /// Parameters:
  ///
  /// * [NewEvent] newEvent (required):
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<Response> createTeamWithHttpInfo(NewEvent newEvent, { int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    // ignore: prefer_const_declarations
    final path = r'/api/teams';

    // ignore: prefer_final_locals
    Object? postBody = newEvent;

    final queryParams = <QueryParam>[];
    final headerParams = <String, String>{};
    final formParams = <String, String>{};

    if (tildeckProtocol != null) {
      headerParams[r'Tildeck-Protocol'] = parameterToString(tildeckProtocol);
    }
    if (authorization != null) {
      headerParams[r'authorization'] = parameterToString(authorization);
    }

    const contentTypes = <String>['application/json'];


    return apiClient.invokeAPI(
      path,
      'POST',
      queryParams,
      postBody,
      headerParams,
      formParams,
      contentTypes.isEmpty ? null : contentTypes.first,
      abortTrigger: abortTrigger,
    );
  }

  /// Create a team with its first event
  ///
  /// Parameters:
  ///
  /// * [NewEvent] newEvent (required):
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<void> createTeam(NewEvent newEvent, { int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    final response = await createTeamWithHttpInfo(newEvent, tildeckProtocol: tildeckProtocol, authorization: authorization, abortTrigger: abortTrigger,);
    if (response.statusCode >= HttpStatus.badRequest) {
      throw ApiException(response.statusCode, await _decodeBodyBytes(response));
    }
  }

  /// Invite an email address to a team
  ///
  /// The answer is the same whether an account with the address exists or not.
  ///
  /// Note: This method returns the HTTP [Response].
  ///
  /// Parameters:
  ///
  /// * [String] teamId (required):
  ///   The team's id in base64url without padding
  ///
  /// * [NewInvitation] newInvitation (required):
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<Response> inviteToTeamWithHttpInfo(String teamId, NewInvitation newInvitation, { int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    // ignore: prefer_const_declarations
    final path = r'/api/teams/{team_id}/invitations'
      .replaceAll('{team_id}', teamId);

    // ignore: prefer_final_locals
    Object? postBody = newInvitation;

    final queryParams = <QueryParam>[];
    final headerParams = <String, String>{};
    final formParams = <String, String>{};

    if (tildeckProtocol != null) {
      headerParams[r'Tildeck-Protocol'] = parameterToString(tildeckProtocol);
    }
    if (authorization != null) {
      headerParams[r'authorization'] = parameterToString(authorization);
    }

    const contentTypes = <String>['application/json'];


    return apiClient.invokeAPI(
      path,
      'POST',
      queryParams,
      postBody,
      headerParams,
      formParams,
      contentTypes.isEmpty ? null : contentTypes.first,
      abortTrigger: abortTrigger,
    );
  }

  /// Invite an email address to a team
  ///
  /// The answer is the same whether an account with the address exists or not.
  ///
  /// Parameters:
  ///
  /// * [String] teamId (required):
  ///   The team's id in base64url without padding
  ///
  /// * [NewInvitation] newInvitation (required):
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<SentInvitation?> inviteToTeam(String teamId, NewInvitation newInvitation, { int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    final response = await inviteToTeamWithHttpInfo(teamId, newInvitation, tildeckProtocol: tildeckProtocol, authorization: authorization, abortTrigger: abortTrigger,);
    if (response.statusCode >= HttpStatus.badRequest) {
      throw ApiException(response.statusCode, await _decodeBodyBytes(response));
    }
    // When a remote server returns no body with a status of 204, we shall not decode it.
    // At the time of writing this, `dart:convert` will throw an "Unexpected end of input"
    // FormatException when trying to decode an empty string.
    if (response.body.isNotEmpty && response.statusCode != HttpStatus.noContent) {
      return await apiClient.deserializeAsync(await _decodeBodyBytes(response), 'SentInvitation',) as SentInvitation;
    
    }
    return null;
  }

  /// Leave a team; the server stops serving it to the account at once
  ///
  /// Note: This method returns the HTTP [Response].
  ///
  /// Parameters:
  ///
  /// * [String] teamId (required):
  ///   The team's id in base64url without padding
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<Response> leaveTeamWithHttpInfo(String teamId, { int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    // ignore: prefer_const_declarations
    final path = r'/api/teams/{team_id}/leave'
      .replaceAll('{team_id}', teamId);

    // ignore: prefer_final_locals
    Object? postBody;

    final queryParams = <QueryParam>[];
    final headerParams = <String, String>{};
    final formParams = <String, String>{};

    if (tildeckProtocol != null) {
      headerParams[r'Tildeck-Protocol'] = parameterToString(tildeckProtocol);
    }
    if (authorization != null) {
      headerParams[r'authorization'] = parameterToString(authorization);
    }

    const contentTypes = <String>[];


    return apiClient.invokeAPI(
      path,
      'POST',
      queryParams,
      postBody,
      headerParams,
      formParams,
      contentTypes.isEmpty ? null : contentTypes.first,
      abortTrigger: abortTrigger,
    );
  }

  /// Leave a team; the server stops serving it to the account at once
  ///
  /// Parameters:
  ///
  /// * [String] teamId (required):
  ///   The team's id in base64url without padding
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<void> leaveTeam(String teamId, { int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    final response = await leaveTeamWithHttpInfo(teamId, tildeckProtocol: tildeckProtocol, authorization: authorization, abortTrigger: abortTrigger,);
    if (response.statusCode >= HttpStatus.badRequest) {
      throw ApiException(response.statusCode, await _decodeBodyBytes(response));
    }
  }

  /// Publish the account's public keys
  ///
  /// Stores the keys when the account has none. It never replaces them: the answer always holds the stored keys, and the app compares them with its own.
  ///
  /// Note: This method returns the HTTP [Response].
  ///
  /// Parameters:
  ///
  /// * [NewMemberKeys] newMemberKeys (required):
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<Response> publishMemberKeysWithHttpInfo(NewMemberKeys newMemberKeys, { int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    // ignore: prefer_const_declarations
    final path = r'/api/teams/keys';

    // ignore: prefer_final_locals
    Object? postBody = newMemberKeys;

    final queryParams = <QueryParam>[];
    final headerParams = <String, String>{};
    final formParams = <String, String>{};

    if (tildeckProtocol != null) {
      headerParams[r'Tildeck-Protocol'] = parameterToString(tildeckProtocol);
    }
    if (authorization != null) {
      headerParams[r'authorization'] = parameterToString(authorization);
    }

    const contentTypes = <String>['application/json'];


    return apiClient.invokeAPI(
      path,
      'PUT',
      queryParams,
      postBody,
      headerParams,
      formParams,
      contentTypes.isEmpty ? null : contentTypes.first,
      abortTrigger: abortTrigger,
    );
  }

  /// Publish the account's public keys
  ///
  /// Stores the keys when the account has none. It never replaces them: the answer always holds the stored keys, and the app compares them with its own.
  ///
  /// Parameters:
  ///
  /// * [NewMemberKeys] newMemberKeys (required):
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<MemberKeysView?> publishMemberKeys(NewMemberKeys newMemberKeys, { int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    final response = await publishMemberKeysWithHttpInfo(newMemberKeys, tildeckProtocol: tildeckProtocol, authorization: authorization, abortTrigger: abortTrigger,);
    if (response.statusCode >= HttpStatus.badRequest) {
      throw ApiException(response.statusCode, await _decodeBodyBytes(response));
    }
    // When a remote server returns no body with a status of 204, we shall not decode it.
    // At the time of writing this, `dart:convert` will throw an "Unexpected end of input"
    // FormatException when trying to decode an empty string.
    if (response.body.isNotEmpty && response.statusCode != HttpStatus.noContent) {
      return await apiClient.deserializeAsync(await _decodeBodyBytes(response), 'MemberKeysView',) as MemberKeysView;
    
    }
    return null;
  }

  /// The signed events of a team after one that the device has
  ///
  /// Note: This method returns the HTTP [Response].
  ///
  /// Parameters:
  ///
  /// * [String] teamId (required):
  ///   The team's id in base64url without padding
  ///
  /// * [int] after:
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<Response> readTeamWithHttpInfo(String teamId, { int? after, int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    // ignore: prefer_const_declarations
    final path = r'/api/teams/{team_id}'
      .replaceAll('{team_id}', teamId);

    // ignore: prefer_final_locals
    Object? postBody;

    final queryParams = <QueryParam>[];
    final headerParams = <String, String>{};
    final formParams = <String, String>{};

    if (after != null) {
      queryParams.addAll(_queryParams('', 'after', after));
    }

    if (tildeckProtocol != null) {
      headerParams[r'Tildeck-Protocol'] = parameterToString(tildeckProtocol);
    }
    if (authorization != null) {
      headerParams[r'authorization'] = parameterToString(authorization);
    }

    const contentTypes = <String>[];


    return apiClient.invokeAPI(
      path,
      'GET',
      queryParams,
      postBody,
      headerParams,
      formParams,
      contentTypes.isEmpty ? null : contentTypes.first,
      abortTrigger: abortTrigger,
    );
  }

  /// The signed events of a team after one that the device has
  ///
  /// Parameters:
  ///
  /// * [String] teamId (required):
  ///   The team's id in base64url without padding
  ///
  /// * [int] after:
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<TeamPage?> readTeam(String teamId, { int? after, int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    final response = await readTeamWithHttpInfo(teamId, after: after, tildeckProtocol: tildeckProtocol, authorization: authorization, abortTrigger: abortTrigger,);
    if (response.statusCode >= HttpStatus.badRequest) {
      throw ApiException(response.statusCode, await _decodeBodyBytes(response));
    }
    // When a remote server returns no body with a status of 204, we shall not decode it.
    // At the time of writing this, `dart:convert` will throw an "Unexpected end of input"
    // FormatException when trying to decode an empty string.
    if (response.body.isNotEmpty && response.statusCode != HttpStatus.noContent) {
      return await apiClient.deserializeAsync(await _decodeBodyBytes(response), 'TeamPage',) as TeamPage;
    
    }
    return null;
  }

  /// Take the account's own notice back, or every notice about the member as an owner
  ///
  /// Note: This method returns the HTTP [Response].
  ///
  /// Parameters:
  ///
  /// * [String] teamId (required):
  ///   The team's id in base64url without padding
  ///
  /// * [String] vaultId (required):
  ///
  /// * [String] accountId (required):
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<Response> takeBackEndOfAccessWithHttpInfo(String teamId, String vaultId, String accountId, { int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    // ignore: prefer_const_declarations
    final path = r'/api/teams/{team_id}/vaults/{vault_id}/notices/{account_id}'
      .replaceAll('{team_id}', teamId)
      .replaceAll('{vault_id}', vaultId)
      .replaceAll('{account_id}', accountId);

    // ignore: prefer_final_locals
    Object? postBody;

    final queryParams = <QueryParam>[];
    final headerParams = <String, String>{};
    final formParams = <String, String>{};

    if (tildeckProtocol != null) {
      headerParams[r'Tildeck-Protocol'] = parameterToString(tildeckProtocol);
    }
    if (authorization != null) {
      headerParams[r'authorization'] = parameterToString(authorization);
    }

    const contentTypes = <String>[];


    return apiClient.invokeAPI(
      path,
      'DELETE',
      queryParams,
      postBody,
      headerParams,
      formParams,
      contentTypes.isEmpty ? null : contentTypes.first,
      abortTrigger: abortTrigger,
    );
  }

  /// Take the account's own notice back, or every notice about the member as an owner
  ///
  /// Parameters:
  ///
  /// * [String] teamId (required):
  ///   The team's id in base64url without padding
  ///
  /// * [String] vaultId (required):
  ///
  /// * [String] accountId (required):
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<void> takeBackEndOfAccess(String teamId, String vaultId, String accountId, { int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    final response = await takeBackEndOfAccessWithHttpInfo(teamId, vaultId, accountId, tildeckProtocol: tildeckProtocol, authorization: authorization, abortTrigger: abortTrigger,);
    if (response.statusCode >= HttpStatus.badRequest) {
      throw ApiException(response.statusCode, await _decodeBodyBytes(response));
    }
  }

  /// What changed in the account's teams, and its invitations
  ///
  /// Note: This method returns the HTTP [Response].
  ///
  /// Parameters:
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<Response> teamsOverviewWithHttpInfo({ int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    // ignore: prefer_const_declarations
    final path = r'/api/teams';

    // ignore: prefer_final_locals
    Object? postBody;

    final queryParams = <QueryParam>[];
    final headerParams = <String, String>{};
    final formParams = <String, String>{};

    if (tildeckProtocol != null) {
      headerParams[r'Tildeck-Protocol'] = parameterToString(tildeckProtocol);
    }
    if (authorization != null) {
      headerParams[r'authorization'] = parameterToString(authorization);
    }

    const contentTypes = <String>[];


    return apiClient.invokeAPI(
      path,
      'GET',
      queryParams,
      postBody,
      headerParams,
      formParams,
      contentTypes.isEmpty ? null : contentTypes.first,
      abortTrigger: abortTrigger,
    );
  }

  /// What changed in the account's teams, and its invitations
  ///
  /// Parameters:
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<TeamsOverview?> teamsOverview({ int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    final response = await teamsOverviewWithHttpInfo(tildeckProtocol: tildeckProtocol, authorization: authorization, abortTrigger: abortTrigger,);
    if (response.statusCode >= HttpStatus.badRequest) {
      throw ApiException(response.statusCode, await _decodeBodyBytes(response));
    }
    // When a remote server returns no body with a status of 204, we shall not decode it.
    // At the time of writing this, `dart:convert` will throw an "Unexpected end of input"
    // FormatException when trying to decode an empty string.
    if (response.body.isNotEmpty && response.statusCode != HttpStatus.noContent) {
      return await apiClient.deserializeAsync(await _decodeBodyBytes(response), 'TeamsOverview',) as TeamsOverview;
    
    }
    return null;
  }
}
