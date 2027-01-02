import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/database/database_kind.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/vault/copy_between_vaults.dart';
import 'package:tildeck/vault/host_settings.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';

import 'hosts_support.dart';
import 'test_secrets.dart';

HostEntry _host(
  String id, {
  String group = '',
  String username = 'ops',
  String? password,
  String? keyId,
  String? identityId,
  String? jumpHostId,
  String? proxyId,
  TelnetAccess? telnet,
}) => HostEntry(
  id: id,
  name: id,
  group: group,
  host: '$id.example.com',
  username: username,
  password: password,
  auth: keyId == null ? HostAuth.password : HostAuth.key,
  keyId: keyId,
  identityId: identityId,
  jumpHostId: jumpHostId,
  proxyId: proxyId,
  telnet: telnet,
);

KeyEntry _key(String id, {String? passphrase}) =>
    KeyEntry(id: id, name: id, privateKey: testSecret(), passphrase: passphrase, keyType: 'ssh-ed25519');

EntrySecret _password(VaultEntry entry) => (entryId: entry.id, kind: SecretKind.password);
EntrySecret _privateKey(KeyEntry key) => (entryId: key.id, kind: SecretKind.privateKey);

void main() {
  late Vault target;

  setUp(() async => target = await newVault([]));

  Future<Vault> copied(Vault from, List<VaultEntry> entries, {Set<EntrySecret>? ticked}) async {
    final plan = CopyPlan.of(from, entries);
    final copies = plan.copiesInto(target, ticked ?? plan.secrets.toSet()).entries;
    expect(copies.map((copy) => from.entry<VaultEntry>(copy.id)), everyElement(isNull));
    await target.putAll(copies);
    return target;
  }

  HostEntry copyOf(HostEntry host) => target.hosts.singleWhere((copy) => copy.name == host.name);

  test('a host brings its identity, key, proxy, startup snippet, and the whole chain of jump hosts', () async {
    final key = _key('key', passphrase: testSecret());
    final identity = IdentityEntry(id: 'identity', name: 'deploy', username: 'deploy', keyId: key.id);
    final proxy = ProxyEntry(
      id: 'proxy',
      name: 'office',
      host: 'proxy.example.com',
      port: 1080,
      password: testSecret(),
    );
    const snippet = SnippetEntry(id: 'snippet', name: 'greet', command: 'uptime', folder: 'Daily');
    final outer = _host('outer', proxyId: proxy.id), inner = _host('inner', jumpHostId: outer.id);
    final web = HostEntry(
      id: 'web',
      name: 'web',
      host: 'web.example.com',
      username: '',
      identityId: identity.id,
      jumpHostId: inner.id,
      startupSnippetId: snippet.id,
    );
    final entries = [key, identity, proxy, snippet, outer, inner, web];
    final from = await newVault(entries);
    final before = [for (final entry in entries) jsonEncode(from.entry<VaultEntry>(entry.id)!.dataJson())];
    await copied(from, [web]);
    final copy = copyOf(web);
    expect(jumpChainOf(target, copy).map((hop) => hop.name), ['inner', 'outer']);
    expect(ProxyChoice.of(target, copyOf(outer)).proxy?.password == proxy.password, isTrue);
    final signIn = SignIn.of(target, copy);
    expect(signIn.username, 'deploy');
    final copiedKey = target.entry<KeyEntry>(signIn.keyId)!;
    expect(sameValues([copiedKey.privateKey, copiedKey.passphrase], [key.privateKey, key.passphrase]), isTrue);
    expect(target.entry<SnippetEntry>(startupSnippetIdOf(target, copy))?.command, 'uptime');
    expect(target.snippetFolders.single.name, 'Daily');
    for (final (i, entry) in entries.indexed) {
      expect(jsonEncode(from.entry<VaultEntry>(entry.id)!.dataJson()) == before[i], isTrue, reason: entry.id);
    }
  });

  test('what two entries share is copied once, also when jump hosts lead back to each other', () async {
    final key = _key('key');
    final a = _host('a', keyId: key.id, jumpHostId: 'b'), b = _host('b', keyId: key.id, jumpHostId: 'a');
    final from = await newVault([key, a, b]);
    await copied(from, [a, b]);
    expect(target.hosts, hasLength(2));
    expect(target.keys, hasLength(1));
    expect(copyOf(a).jumpHostId, copyOf(b).id);
    expect(copyOf(b).jumpHostId, copyOf(a).id);
  });

  test('a host brings its databases, each with its password only when it is ticked', () async {
    DatabaseEntry database(String name, String hostId) => DatabaseEntry(
      id: name,
      hostId: hostId,
      kind: DatabaseKind.postgres,
      port: 5432,
      username: 'app',
      password: testSecret(),
      database: name,
    );
    final gate = _host('gate'), web = _host('web', jumpHostId: 'gate'), other = _host('other');
    final shop = database('shop', 'web'), blog = database('blog', 'web');
    final from = await newVault([gate, web, other, shop, blog, database('proxy', 'gate'), database('wiki', 'other')]);
    expect(CopyPlan.of(from, [web]).comingAlong(const {}).map((entry) => entry.id).toSet(), {'gate', 'shop', 'blog'});
    await copied(from, [web], ticked: {_password(shop)});
    final [copiedBlog, copiedShop] = target.databasesOn(copyOf(web).id);
    expect((copiedBlog.database, copiedBlog.username, copiedBlog.password), ('blog', 'app', null));
    expect(copiedShop.password == shop.password, isTrue);
    expect(target.databasesOn(copyOf(gate).id), isEmpty);
    expect(from.databasesOn('web'), hasLength(2));
  });

  group('secrets', () {
    late KeyEntry key;
    late IdentityEntry identity;
    late ProxyEntry proxy;
    late HostEntry web, router;
    late Vault from;

    setUp(() async {
      key = _key('key', passphrase: testSecret());
      identity = IdentityEntry(
        id: 'identity',
        name: 'deploy',
        username: 'deploy',
        password: testSecret(),
        keyId: key.id,
      );
      proxy = ProxyEntry(id: 'proxy', name: 'office', host: 'proxy.example.com', port: 1080, password: testSecret());
      web = _host('web', identityId: identity.id, password: testSecret(), proxyId: proxy.id);
      router = _host(
        'router',
        password: testSecret(),
        telnet: TelnetAccess(username: 'admin', password: testSecret()),
      );
      from = await newVault([key, identity, proxy, web, router]);
    });

    test('are all listed, except a password that the host never uses', () {
      expect(CopyPlan.of(from, [web, router]).secrets.toSet(), {
        _password(identity),
        _privateKey(key),
        _password(proxy),
        _password(router),
        (entryId: router.id, kind: SecretKind.telnetPassword),
      });
    });

    test('stay behind unless they are ticked, and a key goes nowhere without its private key', () async {
      await copied(from, [web, router], ticked: const {});
      final written = jsonEncode([
        for (final entry in [...target.hosts, ...target.identities, ...target.proxies]) entry.dataJson(),
      ]);
      for (final secret in [
        key.privateKey,
        key.passphrase,
        identity.password,
        proxy.password,
        web.password,
        router.password,
        router.telnet!.password,
      ]) {
        expect(written.contains(secret!), isFalse);
      }
      expect(target.keys, isEmpty);
      expect(target.identities.single.keyId, isNull);
      expect(SignIn.of(target, copyOf(web)).isLeftToTheUser, isTrue);
      expect(SignIn.of(target, copyOf(router)).isLeftToTheUser, isTrue);
    });

    test('are copied one by one', () async {
      await copied(from, [web, router], ticked: {_password(router), _privateKey(key)});
      expect(copyOf(router).password == router.password, isTrue);
      expect(copyOf(router).telnet?.password, isNull);
      expect(target.identities.single.password, isNull);
      expect(target.identities.single.keyId, target.keys.single.id);
      expect(target.proxies.single.password, isNull);
    });

    test('of a key by itself decide whether anything is copied', () {
      final plan = CopyPlan.of(from, [key]);
      expect(plan.copiesSomething(const {}), isFalse);
      expect(plan.copiesInto(target, const {}).entries, isEmpty);
      expect(plan.copiesSomething({_privateKey(key)}), isTrue);
    });
  });

  test('without its groups the copy still connects as the host did', () async {
    final secret = testSecret(), telnetSecret = testSecret();
    final key = _key('key');
    final jump = _host('jump', password: testSecret());
    const snippet = SnippetEntry(id: 'snippet', name: 'greet', command: 'uptime');
    final outer = GroupEntry(
      id: 'outer',
      name: 'Prod',
      username: 'root',
      password: secret,
      port: 2222,
      jumpHostId: jump.id,
      startupSnippetId: snippet.id,
      env: const {'A': 'group', 'B': 'group'},
      terminalTheme: 'nord',
      telnetUsername: 'admin',
      telnetPassword: telnetSecret,
      telnetPort: 2323,
      agentForwarding: true,
      allowOldAlgorithms: true,
      mosh: true,
      moshCommand: 'mosh-server',
      terminalType: 'vt100',
      charset: TerminalCharset.values.last,
      backspaceIsCtrlH: true,
    );
    final nearer = GroupEntry(id: 'nearer', name: 'Prod/Web', username: 'deploy');
    final web = HostEntry(
      id: 'web',
      name: 'web',
      group: 'Prod/Web',
      host: 'web.example.com',
      username: '',
      env: const {'B': 'own'},
      telnet: const TelnetAccess(),
    );
    final withKey = _host('with-key', group: 'Prod', keyId: key.id);
    final direct = HostEntry(
      id: 'direct',
      name: 'direct',
      group: 'Prod',
      host: 'direct.example.com',
      username: 'own',
      noJumpHost: true,
      noStartupSnippet: true,
      agentForwarding: false,
      port: 22,
      ownPort: true,
    );
    final from = await newVault([key, jump, snippet, outer, nearer, web, withKey, direct]);
    await copied(from, [web, withKey, direct]);
    expect(target.groups, isEmpty);
    for (final host in [web, withKey, direct, web.overTelnet]) {
      final copy = host.isTelnet ? copyOf(host).overTelnet : copyOf(host);
      expect(copy.group, '');
      final before = SignIn.of(from, host), after = SignIn.of(target, copy);
      expect(after.username, before.username);
      expect(after.password == before.password, isTrue);
      expect(target.entry<KeyEntry>(after.keyId)?.name, before.keyId);
      expect(portOf(target, copy), portOf(from, host));
      List<Object?> session(Vault vault, HostEntry host) {
        final settings = SessionSettings.of(vault, host);
        return [
          settings.agentForwarding,
          settings.allowOldAlgorithms,
          settings.mosh,
          settings.moshCommand,
          settings.terminalType,
          settings.charset,
          settings.backspaceIsCtrlH,
          terminalThemeOf(vault, host),
          vault.entry<SnippetEntry>(startupSnippetIdOf(vault, host))?.name,
          [for (final hop in jumpChainOf(vault, host)) hop.name],
        ];
      }

      expect(session(target, copy), session(from, host));
    }
    expect(copyOf(web).env, {'A': 'group', 'B': 'own'});
    expect(portOf(target, copyOf(direct)), 22);
    expect(SignIn.of(target, copyOf(web)).username, 'deploy');
  });

  test('the identity of a group goes along as an identity, unless the host signs in under another name', () async {
    final identity = IdentityEntry(id: 'identity', name: 'deploy', username: 'deploy', password: testSecret());
    final group = GroupEntry(id: 'group', name: 'Prod', identityId: identity.id);
    final web = _host('web', group: 'Prod', username: ''), other = _host('other', group: 'Prod', username: 'root');
    final from = await newVault([identity, group, web, other]);
    await copied(from, [web, other]);
    expect(copyOf(web).identityId, target.identities.single.id);
    expect(copyOf(web).password, isNull);
    final signIn = SignIn.of(target, copyOf(other));
    expect((signIn.username, signIn.password == identity.password), ('root', true));
  });

  test('what a shared vault cannot hold is left out and named', () async {
    const deviceKey = KeyEntry(
      id: 'device',
      name: 'laptop',
      deviceKey: DeviceKey(id: 'chip', device: 'laptop'),
      keyType: 'ecdsa-sha2-nistp256',
      fingerprint: 'SHA256:x',
      publicKey: 'ecdsa-sha2-nistp256 AAAA',
    );
    final securityKey = KeyEntry(
      id: 'token',
      name: 'token',
      privateKey: testSecret(),
      keyType: 'sk-ssh-ed25519@openssh.com',
    );
    const relay = RelayEntry(id: 'relay', name: 'office', agentId: 'agent');
    const link = CloudLinkEntry(id: 'link', provider: CloudProvider.aws, groupId: 'group', hostIdSeed: 'seed');
    const origin = CloudOrigin(
      linkId: 'link',
      provider: CloudProvider.aws,
      machine: 'i-1',
      name: 'web',
      address: '192.0.2.1',
    );
    final web = _host('web', keyId: deviceKey.id, proxyId: relay.id).copyWith(cloud: () => origin);
    final db = _host('db', keyId: securityKey.id, proxyId: relay.id);
    final from = await newVault([deviceKey, securityKey, relay, link, web, db]);
    final plan = CopyPlan.of(from, [web, db]);
    expect(
      {
        for (final (:entry, :usedBy) in plan.leftOut) entry.id: [for (final host in usedBy) host.id],
      },
      {
        'device': <String>[],
        'token': <String>[],
        'relay': ['web', 'db'],
        'link': ['web'],
      },
    );
    expect(plan.secrets, isEmpty);
    final copies = plan.copiesInto(target, const {}).entries;
    expect(copies.every(SharedVault.canHold), isTrue);
    await target.putAll(copies);
    expect(target.hosts, hasLength(2));
    expect((copyOf(web).keyId, copyOf(web).proxyId, copyOf(web).cloud), (null, null, null));
    expect(ProxyChoice.of(target, copyOf(web)).isNone, isTrue);
  });

  test('a jump host or proxy that is gone is dropped, and the plan says so', () async {
    final web = _host('web', jumpHostId: 'gone'), db = _host('db', proxyId: 'gone'), fine = _host('fine');
    final from = await newVault([web, db, fine]);
    final plan = CopyPlan.of(from, [web, db, fine]);
    expect(plan.withoutTheirRoute.map((host) => host.name), ['web', 'db']);
    await copied(from, [web, db, fine]);
    expect(target.hosts.every((host) => host.jumpHostId == null && host.proxyId == null), isTrue);
  });

  test('a port forwarding rule brings its host and starts nowhere by itself', () async {
    final web = _host('web');
    final rule = PortForwardEntry(
      id: 'rule',
      name: 'database',
      hostId: web.id,
      bindPort: 5432,
      destHost: 'db',
      destPort: 5432,
      autoStart: true,
    );
    const lost = PortForwardEntry(id: 'lost', name: 'lost', hostId: 'gone', bindPort: 1080, kind: ForwardKind.dynamic);
    final from = await newVault([web, rule, lost]);
    await copied(from, [rule, lost]);
    final byName = {for (final copy in target.forwards) copy.name: copy};
    expect(byName['database']!.hostId, target.hosts.single.id);
    expect((byName['database']!.summary, byName['database']!.autoStart), (rule.summary, false));
    expect(target.entry<HostEntry>(byName['lost']!.hostId), isNull);
  });

  test('a host brings the port forwarding rules on it, and not those of its jump host', () async {
    PortForwardEntry rule(String hostId) => PortForwardEntry(
      id: 'rule-$hostId',
      name: 'rule of $hostId',
      hostId: hostId,
      bindPort: 1080,
      kind: ForwardKind.dynamic,
      autoStart: true,
    );
    final gate = _host('gate'), web = _host('web', jumpHostId: 'gate'), other = _host('other');
    final from = await newVault([
      gate,
      web,
      other,
      for (final host in [gate, web, other]) rule(host.id),
    ]);
    await copied(from, [web]);
    final copy = target.forwards.single;
    expect((copy.name, copy.hostId, copy.autoStart), ('rule of web', copyOf(web).id, false));
  });

  test('a snippet keeps its folder by name, and as hosts only those copied with it', () async {
    final web = _host('web'), db = _host('db');
    final snippets = [
      SnippetEntry(id: 'a', name: 'a', command: 'a', folder: 'Nginx', targets: [web.id, db.id]),
      const SnippetEntry(id: 'b', name: 'b', command: 'b', folder: 'Backups'),
      const SnippetEntry(id: 'c', name: 'c', command: 'c', folder: 'Backups'),
    ];
    final from = await newVault([web, db, ...snippets]);
    await target.put(const SnippetFolderEntry(id: 'there', name: 'Nginx'));
    await copied(from, [...snippets, web]);
    expect(target.snippetFolders.map((folder) => folder.name), unorderedEquals(['Nginx', 'Backups']));
    expect(target.snippets.first.targets, [target.hosts.single.id]);
    expect(target.snippets.map((snippet) => snippet.folder), ['Nginx', 'Backups', 'Backups']);
  });

  test('fields this version does not know are not copied, since they may be secret', () async {
    final hidden = testSecret();
    final web = _host('web').changedBy({'later_field': hidden});
    final from = await newVault([web]);
    await copied(from, [web]);
    expect(target.hosts.single.newerFields, isEmpty);
  });
}
