//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;


class SharedVaultsApi {
  SharedVaultsApi([ApiClient? apiClient]) : apiClient = apiClient ?? defaultApiClient;

  final ApiClient apiClient;

  /// The records of a shared vault stored after a revision, in order
  ///
  /// Note: This method returns the HTTP [Response].
  ///
  /// Parameters:
  ///
  /// * [String] vaultId (required):
  ///
  /// * [int] since:
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<Response> pullSharedRecordsWithHttpInfo(String vaultId, { int? since, int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    // ignore: prefer_const_declarations
    final path = r'/api/sync/vaults/{vault_id}/records'
      .replaceAll('{vault_id}', vaultId);

    // ignore: prefer_final_locals
    Object? postBody;

    final queryParams = <QueryParam>[];
    final headerParams = <String, String>{};
    final formParams = <String, String>{};

    if (since != null) {
      queryParams.addAll(_queryParams('', 'since', since));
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

  /// The records of a shared vault stored after a revision, in order
  ///
  /// Parameters:
  ///
  /// * [String] vaultId (required):
  ///
  /// * [int] since:
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<SharedPull?> pullSharedRecords(String vaultId, { int? since, int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    final response = await pullSharedRecordsWithHttpInfo(vaultId, since: since, tildeckProtocol: tildeckProtocol, authorization: authorization, abortTrigger: abortTrigger,);
    if (response.statusCode >= HttpStatus.badRequest) {
      throw ApiException(response.statusCode, await _decodeBodyBytes(response));
    }
    // When a remote server returns no body with a status of 204, we shall not decode it.
    // At the time of writing this, `dart:convert` will throw an "Unexpected end of input"
    // FormatException when trying to decode an empty string.
    if (response.body.isNotEmpty && response.statusCode != HttpStatus.noContent) {
      return await apiClient.deserializeAsync(await _decodeBodyBytes(response), 'SharedPull',) as SharedPull;
    
    }
    return null;
  }

  /// Store changes to a shared vault
  ///
  /// Stores each change that is exactly the next version of its record, and reports the others with the current record. A change that is in neither list is sent again in a later push.
  ///
  /// Note: This method returns the HTTP [Response].
  ///
  /// Parameters:
  ///
  /// * [String] vaultId (required):
  ///
  /// * [SharedPush] sharedPush (required):
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<Response> pushSharedRecordsWithHttpInfo(String vaultId, SharedPush sharedPush, { int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    // ignore: prefer_const_declarations
    final path = r'/api/sync/vaults/{vault_id}/records'
      .replaceAll('{vault_id}', vaultId);

    // ignore: prefer_final_locals
    Object? postBody = sharedPush;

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

  /// Store changes to a shared vault
  ///
  /// Stores each change that is exactly the next version of its record, and reports the others with the current record. A change that is in neither list is sent again in a later push.
  ///
  /// Parameters:
  ///
  /// * [String] vaultId (required):
  ///
  /// * [SharedPush] sharedPush (required):
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<SharedPushResult?> pushSharedRecords(String vaultId, SharedPush sharedPush, { int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    final response = await pushSharedRecordsWithHttpInfo(vaultId, sharedPush, tildeckProtocol: tildeckProtocol, authorization: authorization, abortTrigger: abortTrigger,);
    if (response.statusCode >= HttpStatus.badRequest) {
      throw ApiException(response.statusCode, await _decodeBodyBytes(response));
    }
    // When a remote server returns no body with a status of 204, we shall not decode it.
    // At the time of writing this, `dart:convert` will throw an "Unexpected end of input"
    // FormatException when trying to decode an empty string.
    if (response.body.isNotEmpty && response.statusCode != HttpStatus.noContent) {
      return await apiClient.deserializeAsync(await _decodeBodyBytes(response), 'SharedPushResult',) as SharedPushResult;
    
    }
    return null;
  }

  /// Give a shared vault a new key: the signed event, the sealed keys, and every record encrypted again
  ///
  /// Everything is stored together or not at all. Records that are left out are gone.
  ///
  /// Note: This method returns the HTTP [Response].
  ///
  /// Parameters:
  ///
  /// * [String] vaultId (required):
  ///
  /// * [NewGeneration] newGeneration (required):
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<Response> replaceSharedVaultKeyWithHttpInfo(String vaultId, NewGeneration newGeneration, { int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    // ignore: prefer_const_declarations
    final path = r'/api/sync/vaults/{vault_id}/key'
      .replaceAll('{vault_id}', vaultId);

    // ignore: prefer_final_locals
    Object? postBody = newGeneration;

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

  /// Give a shared vault a new key: the signed event, the sealed keys, and every record encrypted again
  ///
  /// Everything is stored together or not at all. Records that are left out are gone.
  ///
  /// Parameters:
  ///
  /// * [String] vaultId (required):
  ///
  /// * [NewGeneration] newGeneration (required):
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<void> replaceSharedVaultKey(String vaultId, NewGeneration newGeneration, { int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    final response = await replaceSharedVaultKeyWithHttpInfo(vaultId, newGeneration, tildeckProtocol: tildeckProtocol, authorization: authorization, abortTrigger: abortTrigger,);
    if (response.statusCode >= HttpStatus.badRequest) {
      throw ApiException(response.statusCode, await _decodeBodyBytes(response));
    }
  }
}
