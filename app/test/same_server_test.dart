import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/proxy.dart';
import 'package:tildeck/ssh/ssh_connector.dart';

import 'test_secrets.dart';

void main() {
  ConnectionTarget target({
    String host = 'web.test',
    int port = 22,
    String username = 'ops',
    String? password,
    ConnectionTarget? jump,
    ProxyConfig? proxy,
    ConnectionProtocol protocol = ConnectionProtocol.ssh,
  }) => ConnectionTarget(
    host: host,
    port: port,
    username: username,
    password: password,
    jump: jump,
    proxy: proxy,
    protocol: protocol,
  );
  ConnectionTarget gate(String host, {String username = 'gate', ConnectionTarget? jump, ProxyConfig? proxy}) =>
      target(host: host, username: username, jump: jump, proxy: proxy);
  ProxyConfig proxy(String host, {String? password}) =>
      ProxyConfig(kind: ProxyKind.socks5, host: host, port: 1080, password: password);

  test('another way to sign in is still the same server', () {
    expect(target(password: testSecret()).reachesSameServer(target(password: testSecret())), isTrue);
    expect(
      target(jump: gate('gate', username: 'a')).reachesSameServer(target(jump: gate('gate', username: 'b'))),
      isTrue,
    );
    expect(target(proxy: proxy('p', password: testSecret())).reachesSameServer(target(proxy: proxy('p'))), isTrue);
  });

  test('another address, user, protocol, jump host, or proxy is another server', () {
    final direct = target();
    for (final other in [
      target(host: 'db.test'),
      target(port: 2222),
      target(username: 'root'),
      target(protocol: ConnectionProtocol.telnet),
      target(jump: gate('gate')),
      target(proxy: proxy('p')),
    ]) {
      expect(other.reachesSameAddress(direct), other.username == 'root');
      expect(other.reachesSameServer(direct), isFalse);
      expect(direct.reachesSameServer(other), isFalse);
    }
    expect(target(jump: gate('one')).reachesSameServer(target(jump: gate('two'))), isFalse);
    expect(target(proxy: proxy('one')).reachesSameServer(target(proxy: proxy('two'))), isFalse);
    expect(
      target(jump: gate('gate', jump: gate('one'))).reachesSameServer(target(jump: gate('gate', jump: gate('two')))),
      isFalse,
    );
    expect(
      target(
        jump: gate('gate', proxy: proxy('one')),
      ).reachesSameServer(target(jump: gate('gate', proxy: proxy('two')))),
      isFalse,
    );
  });
}
