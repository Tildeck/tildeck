import 'dart:io';

import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:http/http.dart' as http;
import 'package:tildeck_api/api.dart';

/// The sync protocol this app speaks. Must match the server's
/// PROTOCOL_VERSION (server/app/protocol.py) for sync to be allowed.
const int kProtocolVersion = 1;

/// Why a server check failed. Each one maps to a localized message.
enum ServerProblem { invalidAddress, unreachable, notTildeck, unsupportedProtocol, databaseUnavailable }

sealed class ServerCheckResult {
  const ServerCheckResult();
}

class ServerReady extends ServerCheckResult {
  const ServerReady(this.address, this.info);

  final Uri address;
  final ServerInfo info;
}

class ServerFailed extends ServerCheckResult {
  const ServerFailed(this.problem);
  final ServerProblem problem;
}

class ServerChecker {
  ServerChecker({http.Client? client, this.allowsLocalHttp = !kReleaseMode}) : _client = client ?? http.Client();

  static const _patience = Duration(seconds: 15);

  final http.Client _client;
  final bool allowsLocalHttp;

  Uri? parseAddress(String input) {
    final typed = input.trim();
    final scheme = RegExp('^https?://', caseSensitive: false).stringMatch(typed)?.toLowerCase();
    final rest = typed.substring(scheme?.length ?? 0);
    if (rest.contains(RegExp(r'\s|://'))) return null;
    final uri = Uri.tryParse('https://$rest');
    if (uri == null || uri.host.isEmpty || uri.userInfo.isNotEmpty) return null;
    return Uri(
      scheme: scheme == 'http://' && allowsLocalHttp && _isLoopback(uri.host) ? 'http' : 'https',
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: uri.path.replaceFirst(RegExp(r'/+$'), ''),
    );
  }

  static bool _isLoopback(String host) {
    final h = host.toLowerCase();
    if (h == 'localhost' || h == '::1' || h == '[::1]') return true;
    final ip = InternetAddress.tryParse(h);
    return ip != null && ip.isLoopback;
  }

  Future<ServerCheckResult> check(String address) =>
      _check(address).timeout(_patience, onTimeout: () => const ServerFailed(ServerProblem.unreachable));

  Future<ServerCheckResult> _check(String address) async {
    final base = parseAddress(address);
    if (base == null) return const ServerFailed(ServerProblem.invalidAddress);

    final client = ApiClient(basePath: base.toString())..client = _client;
    final api = HealthApi(client);
    final ServerInfo? info;
    try {
      info = await api.getServerInfo();
    } on ApiException catch (e) {
      final noAnswer = e.innerException != null || e.code >= 500;
      return ServerFailed(noAnswer ? ServerProblem.unreachable : ServerProblem.notTildeck);
    } catch (_) {
      return const ServerFailed(ServerProblem.notTildeck);
    }
    if (info == null || info.name != ServerInfoNameEnum.tildeck) {
      return const ServerFailed(ServerProblem.notTildeck);
    }
    if (info.protocolVersion != kProtocolVersion) {
      return const ServerFailed(ServerProblem.unsupportedProtocol);
    }

    Readiness? ready;
    try {
      final response = await api.getReadinessWithHttpInfo();
      ready = await client.deserializeAsync(response.body, 'Readiness') as Readiness?;
    } catch (_) {
      ready = null;
    }
    if (ready?.error == ErrorCode.databaseUnavailable) {
      return const ServerFailed(ServerProblem.databaseUnavailable);
    }
    return ServerReady(base, info);
  }
}
