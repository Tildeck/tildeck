//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;


class RelayApi {
  RelayApi([ApiClient? apiClient]) : apiClient = apiClient ?? defaultApiClient;

  final ApiClient apiClient;

  /// Add Agent
  ///
  /// Note: This method returns the HTTP [Response].
  ///
  /// Parameters:
  ///
  /// * [NewRelayAgent] newRelayAgent (required):
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<Response> addRelayAgentWithHttpInfo(NewRelayAgent newRelayAgent, { int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    // ignore: prefer_const_declarations
    final path = r'/api/relay/agents';

    // ignore: prefer_final_locals
    Object? postBody = newRelayAgent;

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

  /// Add Agent
  ///
  /// Parameters:
  ///
  /// * [NewRelayAgent] newRelayAgent (required):
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<AddedRelayAgent?> addRelayAgent(NewRelayAgent newRelayAgent, { int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    final response = await addRelayAgentWithHttpInfo(newRelayAgent, tildeckProtocol: tildeckProtocol, authorization: authorization, abortTrigger: abortTrigger,);
    if (response.statusCode >= HttpStatus.badRequest) {
      throw ApiException(response.statusCode, await _decodeBodyBytes(response));
    }
    // When a remote server returns no body with a status of 204, we shall not decode it.
    // At the time of writing this, `dart:convert` will throw an "Unexpected end of input"
    // FormatException when trying to decode an empty string.
    if (response.body.isNotEmpty && response.statusCode != HttpStatus.noContent) {
      return await apiClient.deserializeAsync(await _decodeBodyBytes(response), 'AddedRelayAgent',) as AddedRelayAgent;
    
    }
    return null;
  }

  /// List Agents
  ///
  /// Note: This method returns the HTTP [Response].
  ///
  /// Parameters:
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<Response> listRelayAgentsWithHttpInfo({ int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    // ignore: prefer_const_declarations
    final path = r'/api/relay/agents';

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

  /// List Agents
  ///
  /// Parameters:
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<List<RelayAgentView>?> listRelayAgents({ int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    final response = await listRelayAgentsWithHttpInfo(tildeckProtocol: tildeckProtocol, authorization: authorization, abortTrigger: abortTrigger,);
    if (response.statusCode >= HttpStatus.badRequest) {
      throw ApiException(response.statusCode, await _decodeBodyBytes(response));
    }
    // When a remote server returns no body with a status of 204, we shall not decode it.
    // At the time of writing this, `dart:convert` will throw an "Unexpected end of input"
    // FormatException when trying to decode an empty string.
    if (response.body.isNotEmpty && response.statusCode != HttpStatus.noContent) {
      final responseBody = await _decodeBodyBytes(response);
      return (await apiClient.deserializeAsync(responseBody, 'List<RelayAgentView>') as List)
        .cast<RelayAgentView>()
        .toList(growable: false);

    }
    return null;
  }

  /// Remove Own Agent
  ///
  /// Note: This method returns the HTTP [Response].
  ///
  /// Parameters:
  ///
  /// * [String] agentId (required):
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<Response> removeRelayAgentWithHttpInfo(String agentId, { int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    // ignore: prefer_const_declarations
    final path = r'/api/relay/agents/{agent_id}'
      .replaceAll('{agent_id}', agentId);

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

  /// Remove Own Agent
  ///
  /// Parameters:
  ///
  /// * [String] agentId (required):
  ///
  /// * [int] tildeckProtocol:
  ///
  /// * [String] authorization:
  Future<void> removeRelayAgent(String agentId, { int? tildeckProtocol, String? authorization, Future<void>? abortTrigger, }) async {
    final response = await removeRelayAgentWithHttpInfo(agentId, tildeckProtocol: tildeckProtocol, authorization: authorization, abortTrigger: abortTrigger,);
    if (response.statusCode >= HttpStatus.badRequest) {
      throw ApiException(response.statusCode, await _decodeBodyBytes(response));
    }
  }
}
