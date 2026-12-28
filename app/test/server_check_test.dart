import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tildeck/server_check.dart';

http.Response json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

MockClient server({Object? info, int infoStatus = 200, Object? ready, int readyStatus = 200}) {
  return MockClient((request) async {
    switch (request.url.path) {
      case '/api/info':
        return json(info ?? {'name': 'tildeck', 'version': '0.0.0', 'protocol_version': kProtocolVersion}, infoStatus);
      case '/api/health/ready':
        return json(ready ?? {'status': 'ok', 'database': 'ok', 'error': null}, readyStatus);
    }
    return http.Response('not found', 404);
  });
}

void main() {
  test('a matching server with a database is ready', () async {
    final result = await ServerChecker(client: server()).check('https://sync.example.com/');
    expect(result, isA<ServerReady>());
    expect('${(result as ServerReady).address}', 'https://sync.example.com');
    expect(result.info.version, '0.0.0');
  });

  testWidgets('a server that never answers is unreachable, not a wait without end', (tester) async {
    final silent = MockClient((_) => Completer<http.Response>().future);
    ServerCheckResult? result;
    unawaited(ServerChecker(client: silent).check('sync.example.com').then((r) => result = r));
    await tester.pump(const Duration(seconds: 20));
    expect((result as ServerFailed?)?.problem, ServerProblem.unreachable);
  });

  test('what is not a server address is rejected before any request', () async {
    var requests = 0;
    final client = MockClient((_) async {
      requests++;
      return http.Response('', 200);
    });
    for (final input in ['ftp://sync.example.com', 'dana@example.com', 'sync example', 'https://', '', '   ']) {
      final result = await ServerChecker(client: client).check(input);
      expect((result as ServerFailed).problem, ServerProblem.invalidAddress, reason: input);
    }
    expect(requests, 0);
  });

  test('every address is https, whatever scheme was pasted', () {
    final released = ServerChecker(client: server(), allowsLocalHttp: false);
    for (final (typed, address) in [
      ('sync.example.com', 'https://sync.example.com'),
      ('  https://Sync.example.com/  ', 'https://sync.example.com'),
      ('http://sync.example.com', 'https://sync.example.com'),
      ('HTTP://10.0.0.5:8280', 'https://10.0.0.5:8280'),
      ('http://localhost:8280', 'https://localhost:8280'),
      ('https://example.com/tildeck/?tab=1#top', 'https://example.com/tildeck'),
      ('[2001:db8::5]:8443', 'https://[2001:db8::5]:8443'),
    ]) {
      expect('${released.parseAddress(typed)}', address, reason: typed);
    }
  });

  test('only a development build reaches plain http, and only on this computer', () {
    final development = ServerChecker(client: server(), allowsLocalHttp: true);
    for (final local in ['http://localhost:8280', 'http://127.0.0.1:8280', 'http://[::1]:8280']) {
      expect('${development.parseAddress(local)}', local);
    }
    for (final elsewhere in ['http://sync.example.com', 'http://10.0.0.5:8280', 'http://my-nas.local']) {
      expect(development.parseAddress(elsewhere)!.scheme, 'https', reason: elsewhere);
    }
    expect('${development.parseAddress('localhost:8280')}', 'https://localhost:8280');
  });

  test('a server speaking another protocol version cannot sync', () async {
    final checker = ServerChecker(
      client: server(info: {'name': 'tildeck', 'version': '9.0.0', 'protocol_version': kProtocolVersion + 1}),
    );
    final result = await checker.check('https://sync.example.com');
    expect((result as ServerFailed).problem, ServerProblem.unsupportedProtocol);
  });

  test('a database outage is reported from the readiness error code', () async {
    final checker = ServerChecker(
      client: server(
        ready: {'status': 'error', 'database': 'error', 'error': 'database_unavailable'},
        readyStatus: 503,
      ),
    );
    final result = await checker.check('https://sync.example.com');
    expect((result as ServerFailed).problem, ServerProblem.databaseUnavailable);
  });

  test('something that is not a Tildeck server is named as such', () async {
    final html = MockClient((_) async => http.Response('<html>hello</html>', 200));
    expect(
      ((await ServerChecker(client: html).check('https://example.com')) as ServerFailed).problem,
      ServerProblem.notTildeck,
    );

    final missing = MockClient((_) async => http.Response('nope', 404));
    expect(
      ((await ServerChecker(client: missing).check('https://example.com')) as ServerFailed).problem,
      ServerProblem.notTildeck,
    );
  });

  test('no answer at all is unreachable', () async {
    final down = MockClient((_) async => throw http.ClientException('connection refused'));
    final result = await ServerChecker(client: down).check('https://sync.example.com');
    expect((result as ServerFailed).problem, ServerProblem.unreachable);
  });
}
