import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/port_forwarding.dart';
import 'package:tildeck/vault/models.dart';

HostAddress ownAddress(String host, int port) => (host, port, sharedVault: null);

RuleToRun ownRule(PortForwardEntry rule, RuleConnect connect) => (id: rule.id, rule: rule, connect: connect);

extension OwnKnownHosts on KnownHosts {
  Future<void> trustOwn(String host, int port, KnownHost key) => trust(ownAddress(host, port), key);
  Future<KnownHost?> lookupOwn(String host, int port) => lookup(ownAddress(host, port));
  Future<HostKeyStatus> checkOwn(String host, int port, KnownHost key) async =>
      (await check(ownAddress(host, port), key)).status;
}
