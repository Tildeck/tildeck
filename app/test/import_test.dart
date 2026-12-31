import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/keys.dart';
import 'package:tildeck/ssh/known_hosts_file.dart';
import 'package:tildeck/ssh/local_files.dart';
import 'package:tildeck/ssh/proxy.dart';
import 'package:tildeck/ssh/ssh_config.dart';
import 'package:tildeck/ui/file_drop.dart';
import 'package:tildeck/ui/import_hosts.dart';
import 'package:tildeck/ui/key_editor.dart' show addKey;
import 'package:tildeck/vault/host_import.dart';
import 'package:tildeck/vault/host_settings.dart';
import 'package:tildeck/vault/import_source.dart';
import 'package:tildeck/vault/imported_host.dart';
import 'package:tildeck/vault/key_passphrases.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'generated_keys.dart';
import 'hosts_support.dart';
import 'known_hosts_file_test.dart' show hashed;
import 'mobaxterm_import_test.dart' show lockedZipOf, sessions, zipOf;
import 'ssh_config_test.dart' show config;
import 'termius_import_test.dart' show TermiusData;
import 'test_secrets.dart';

class FakeFiles extends LocalFiles {
  FakeFiles({this.picked, this.folder});

  final PickedFile? picked;
  final Directory? folder;

  @override
  Future<List<PickedFile>> pickToUpload() async => [?picked];

  @override
  Future<File> downloadTarget(String name) async => File('${folder!.path}/$name');

  @override
  Future<String?> keep(File downloaded, String name) async => downloaded.path;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class PhoneSource extends ImportSource {
  const PhoneSource() : super(environment: const {});

  @override
  bool get computerOffered => false;
}

PickedFile fileOf(String name, String text) => PickedFile(name, null, () => Stream.value(utf8.encode(text)));

void main() {
  Future<ImportResult> importAll(
    PersonalVault vault,
    ImportFound found, {
    Set<String>? only,
    Future<String?> Function(String path)? readKeyFile,
    bool passwords = false,
  }) => importFound(
    vault,
    found,
    hosts: only ?? {for (final h in found.hosts) h.alias},
    keys: {for (final k in found.keys) k.name},
    passwords: passwords,
    readKeyFile: readKeyFile ?? (_) async => null,
  );

  Map<String, HostEntry> byName(PersonalVault vault) => {for (final h in vault.hosts) h.name: h};

  test("a PuTTY session's .ppk key comes in when it has no passphrase", skip: keyFilesSkip, () async {
    final vault = await newVault([]);
    final result = await importAll(
      vault,
      ImportFound(
        hosts: [
          ImportedHost(alias: 'router', hostName: '10.0.0.1', user: 'admin', identityFiles: [r'C:\keys\work.ppk']),
          ImportedHost(alias: 'safe', hostName: '10.0.0.2', user: 'admin', identityFiles: [r'C:\keys\locked.ppk']),
        ],
      ),
      readKeyFile: (path) async => keyFile(path.endsWith('work.ppk') ? 'ed25519-v3-plain.ppk' : 'rsa-v2-encrypted.ppk'),
    );
    expect(
      [result.hosts, result.keys],
      [
        ['router', 'safe'],
        ['work.ppk'],
      ],
    );
    expect(result.unusable, [(name: 'locked.ppk', issue: ImportIssue.keyUnreadable)]);
    final key = vault.keys.single;
    expect(key.fingerprint, keyFileFingerprint('ed25519-v3-plain').fingerprint);
    expect(key.privateKey!.startsWith('-----BEGIN OPENSSH PRIVATE KEY-----'), isTrue, reason: 'kept in OpenSSH form');
    expect(byName(vault)['router']!.keyId, key.id);
  });

  test('hosts come with their keys and every jump host, creating the ones that were not chosen or saved', () async {
    final vault = await newVault([]);
    final ed25519 = await generateKey(KeyKind.ed25519, vault.crypto.sodium, 'test');
    final read = <String>[];
    final result = await importAll(
      vault,
      await readSshConfig(config),
      only: {'web-01', 'db'},
      readKeyFile: (path) async {
        read.add(path);
        return path.endsWith('id_ed25519') ? ed25519 : null;
      },
    );
    expect(
      [result.hosts, result.jumpHosts, result.keys],
      [
        ['web-01', 'db'],
        ['bastion', 'other'],
        ['id_ed25519'],
      ],
    );
    expect(result.unusable, [(name: '~/.ssh/id_rsa', issue: ImportIssue.keyFileMissing)]);
    expect(read.toSet().length, read.length, reason: 'each key file read once');

    final hosts = byName(vault);
    final web = hosts['web-01']!;
    expect((web.host, web.username, web.auth), ('web-01.internal', 'me', HostAuth.key));
    expect(vault.entry<KeyEntry>(web.keyId)!.name, 'id_ed25519');
    expect(web.jumpHostIds, [hosts['bastion']!.id]);
    expect((hosts['bastion']!.host, hosts['bastion']!.port), ('bastion.example.com', 2222));
    expect(hosts['db']!.jumpHostIds, [hosts['bastion']!.id, hosts['other']!.id], reason: 'in the order of ssh');
    expect(hosts['other']!.username, '', reason: 'nobody named one');

    final again = await importAll(
      vault,
      await readSshConfig('Host more\n  IdentityFile k\n  ProxyJump bastion\n'),
      readKeyFile: (_) async => ed25519,
    );
    expect([...again.jumpHosts, ...again.keys], isEmpty, reason: 'both are saved already');
    expect(byName(vault)['more']!.jumpHostIds, [hosts['bastion']!.id]);
  });

  test('a host is saved already only with the same protocol, port and user, its own or its group\'s', () async {
    const group = GroupEntry(id: 'g', name: 'Office', username: 'office', port: 2200);
    final vault = await newVault([
      group,
      const HostEntry(id: 'web', name: 'web', host: 'web.example.com', username: '', group: 'Office'),
      const HostEntry(id: 'switch', name: 'switch', host: '10.0.0.2', port: 2023, username: 'admin'),
      const HostEntry(
        id: 'own',
        name: 'own',
        host: 'own.example.com',
        username: 'root',
        ownPort: true,
        group: 'Office',
      ),
    ]);
    ImportedHost host(String address, {int? port, String? user, bool telnet = false, String group = ''}) =>
        ImportedHost(alias: address, hostName: address, port: port, user: user, telnet: telnet, group: group);
    String? like(ImportedHost host) => savedHostLike(vault, host, username: host.user ?? '')?.id;

    expect(like(host('Web.example.com', port: 2200, user: 'office')), 'web');
    expect(
      like(host('web.example.com', user: 'office', group: 'Office')),
      'web',
      reason: 'it would take the port too',
    );
    expect(like(host('web.example.com', user: 'office')), isNull, reason: 'port 22, outside the group');
    expect(like(host('own.example.com', user: 'root')), 'own');
    expect(
      like(host('own.example.com', user: 'root', group: 'Office')),
      isNull,
      reason: 'this one would use 2200',
    );
    expect(like(host('10.0.0.2', port: 2023, user: 'admin')), 'switch');
    expect(like(host('10.0.0.2', port: 2023, user: 'admin', telnet: true)), isNull);
  });

  test('the server key of a saved host is recognised by the port it takes from its group', () async {
    final vault = await newVault([
      const GroupEntry(id: 'g', name: 'Office', port: 2200),
      const HostEntry(id: 'web', name: 'web', host: 'web.example.com', username: 'root', group: 'Office'),
    ]);
    final file = KnownHostsFile.parse(
      '${hashed('[web.example.com]:2200')} ssh-ed25519 ${base64.encode(List.filled(51, 7))}\n',
    );
    expect(newServerKeys(vault, ImportFound(knownHosts: file)).map((key) => key.server.port), [2200]);
  });

  test('a jump host is found by the port and user it takes from its group', () async {
    final vault = await newVault([
      const GroupEntry(id: 'g', name: 'Office', username: 'office', port: 2200),
      const HostEntry(id: 'j1', name: 'bastion', host: 'bastion.example.com', username: '', group: 'Office'),
    ]);
    final result = await importAll(
      vault,
      ImportFound(
        hosts: [
          ImportedHost(alias: 'web', jumps: ['office@bastion.example.com:2200']),
          ImportedHost(alias: 'db', jumps: ['office@bastion:2200']),
        ],
      ),
    );
    expect(result.jumpHosts, isEmpty);
    expect(
      {
        for (final name in ['web', 'db']) byName(vault)[name]!.jumpHostId,
      },
      {'j1'},
    );

    final again = await importAll(
      vault,
      ImportFound(
        hosts: [
          ImportedHost(alias: 'gate', hostName: 'bastion.example.com', user: 'office', group: 'Office'),
          ImportedHost(alias: 'mail', jumps: ['gate']),
        ],
      ),
      only: {'mail'},
    );
    expect(again.jumpHosts, isEmpty);
    expect(byName(vault)['mail']!.jumpHostId, 'j1');
  });

  test('hosts through the same gateway with different key files each get a jump host with their own key', () async {
    final vault = await newVault([]);
    final north = await generateKey(KeyKind.ed25519, vault.crypto.sodium, 'north');
    final south = await generateKey(KeyKind.ed25519, vault.crypto.sodium, 'south');
    ImportedHost through(String alias, String? keyFile) =>
        ImportedHost(alias: alias, jumps: const ['jump@gate.test:22'], jumpKeyFile: keyFile);
    Future<ImportResult> import(List<ImportedHost> hosts) => importAll(
      vault,
      ImportFound(hosts: hosts),
      readKeyFile: (path) async => switch (path) {
        'north.pem' || 'copy of north.pem' => north,
        'south.pem' => south,
        _ => null,
      },
    );
    HostEntry gateOf(String name) => vault.entry<HostEntry>(byName(vault)[name]!.jumpHostId)!;
    String? keyOf(String name) => vault.entry<KeyEntry>(gateOf(name).keyId)?.name;

    final first = await import([
      through('a', 'north.pem'),
      through('b', 'south.pem'),
      through('c', 'copy of north.pem'),
      through('d', 'gone.pem'),
    ]);
    expect(
      [
        for (final name in ['a', 'b', 'c', 'd']) keyOf(name),
      ],
      ['north.pem', 'south.pem', 'north.pem', null],
    );
    expect(gateOf('c').id, gateOf('a').id);
    expect([
      for (final name in ['a', 'b', 'd']) (gateOf(name).host, gateOf(name).username),
    ], List.filled(3, ('gate.test', 'jump')));
    expect(first.jumpHosts, ['jump@gate.test:22', 'jump@gate.test:22 (2)', 'jump@gate.test:22 (3)']);

    final again = await import([through('e', 'south.pem'), through('f', 'north.pem')]);
    expect([...again.jumpHosts, ...again.keys], isEmpty, reason: 'both are saved already');
    expect((gateOf('e').id, gateOf('f').id), (gateOf('b').id, gateOf('a').id));
  });

  test('a saved jump host with another key does not stand in for a gateway with its own key file', () async {
    final vault = await newVault([
      const KeyEntry(id: 'k', name: 'Old', privateKey: 'x', fingerprint: 'SHA256:old'),
      const HostEntry(id: 'g', name: 'Gate', host: 'gate.test', username: 'jump', auth: HostAuth.key, keyId: 'k'),
    ]);
    final pem = await generateKey(KeyKind.ed25519, vault.crypto.sodium, 'new');
    final result = await importAll(
      vault,
      ImportFound(
        hosts: [
          ImportedHost(alias: 'db', jumps: const ['jump@gate.test:22'], jumpKeyFile: 'new.pem'),
          ImportedHost(alias: 'web', jumps: const ['jump@gate.test:22']),
          ImportedHost(alias: 'mail', jumps: const ['jump@gate.test:22'], jumpKeyFile: 'gone.pem'),
        ],
      ),
      readKeyFile: (path) async => path == 'new.pem' ? pem : null,
    );
    final hosts = byName(vault);
    expect(result.jumpHosts, ['jump@gate.test:22']);
    final newGate = vault.entry<HostEntry>(hosts['db']!.jumpHostId)!;
    expect(vault.entry<KeyEntry>(newGate.keyId)!.name, 'new.pem');
    expect((hosts['web']!.jumpHostId, hosts['mail']!.jumpHostId), ('g', 'g'));
  });

  group('a gateway that is saved with another key', () {
    late PersonalVault vault;
    late Map<String, String> files;
    setUp(() async {
      vault = await newVault([
        const KeyEntry(id: 'k', name: 'Old', privateKey: 'x', fingerprint: 'SHA256:old'),
        const HostEntry(id: 'g', name: 'Gate', host: 'gate.test', username: 'jump', auth: HostAuth.key, keyId: 'k'),
      ]);
      files = {
        for (final name in ['new', 'id_rsa']) name: await generateKey(KeyKind.ed25519, vault.crypto.sodium, name),
      };
    });
    Future<ImportResult> import(String config, String chosen) async => importAll(
      vault,
      await readSshConfig(config, defaultKeyFile: 'id_rsa'),
      only: {chosen},
      readKeyFile: (path) async => files[path],
    );
    const gate = 'Host gate\n  HostName gate.test\n  User jump\n';

    test('does not stand in for the one whose key file the configuration names', () async {
      final first = await import('$gate  IdentityFile new\nHost web\n  ProxyJump gate\n', 'web');
      final newGate = vault.entry<HostEntry>(byName(vault)['web']!.jumpHostId)!;
      expect((newGate.host, vault.entry<KeyEntry>(newGate.keyId)?.name), ('gate.test', 'new'));
      expect(
        [first.jumpHosts, first.alreadySaved],
        [
          ['gate'],
          isEmpty,
        ],
      );

      final again = await import('$gate  IdentityFile new\nHost db\n  ProxyJump gate\n', 'db');
      expect(
        [again.jumpHosts, again.alreadySaved],
        [
          isEmpty,
          ['gate'],
        ],
      );
      expect(byName(vault)['db']!.jumpHostId, newGate.id);
    });

    for (final (reason, keyFile) in [('names no key file', ''), ('names one that is gone', '  IdentityFile gone\n')]) {
      test('is used when the configuration $reason', () async {
        final result = await import('$gate${keyFile}Host web\n  ProxyJump gate\n', 'web');
        expect(result.jumpHosts, isEmpty);
        expect(byName(vault)['web']!.jumpHostId, 'g');
      });
    }
  });

  test('of two configurations with the same gateway but other key files, each host keeps its own', () async {
    final vault = await newVault([]);
    final files = {
      for (final name in ['north', 'south']) name: await generateKey(KeyKind.ed25519, vault.crypto.sodium, name),
    };
    await importAll(
      vault,
      ImportFound.all([
        for (final name in files.keys)
          await readSshConfig('Host gate\n  User jump\n  IdentityFile $name\nHost $name-web\n  ProxyJump gate\n'),
      ]),
      only: {'north-web', 'south-web'},
      readKeyFile: (path) async => files[path],
    );
    String? keyOfGate(String name) =>
        vault.entry<KeyEntry>(vault.entry<HostEntry>(byName(vault)[name]!.jumpHostId)!.keyId)?.name;
    expect((keyOfGate('north-web'), keyOfGate('south-web')), ('north', 'south'));
  });

  test('of two saved jump hosts at one address, the one with the key of the configuration is used', () async {
    final vault = await newVault([]);
    final keys = {
      for (final name in ['a', 'b']) name: await generateKey(KeyKind.ed25519, vault.crypto.sodium, name),
    };
    final gates = [
      for (final name in keys.keys)
        ImportedHost(alias: 'gate-$name', hostName: 'gate.test', user: 'jump', identityFiles: [name]),
    ];
    Future<String?> readKeyFile(String path) async => keys[path];
    await importAll(vault, ImportFound(hosts: gates), readKeyFile: readKeyFile);
    await importAll(
      vault,
      ImportFound(
        hosts: [
          ...gates,
          ImportedHost(alias: 'web', jumps: const ['gate-b']),
        ],
      ),
      only: {'web'},
      readKeyFile: readKeyFile,
    );
    expect(byName(vault)['web']!.jumpHostId, byName(vault)['gate-b']!.id);
  });

  test('a host that is imported itself is the jump host only when the key is the same', () async {
    final vault = await newVault([]);
    final own = await generateKey(KeyKind.ed25519, vault.crypto.sodium, 'own');
    final other = await generateKey(KeyKind.ed25519, vault.crypto.sodium, 'other');
    await importAll(
      vault,
      ImportFound(
        hosts: [
          ImportedHost(alias: 'gate', user: 'jump', identityFiles: const ['own.pem']),
          ImportedHost(alias: 'a', jumps: const ['jump@gate:22'], jumpKeyFile: 'copy.pem'),
          ImportedHost(alias: 'b', jumps: const ['jump@gate:22'], jumpKeyFile: 'other.pem'),
          ImportedHost(alias: 'c', jumps: const ['gate']),
        ],
      ),
      readKeyFile: (path) async => path == 'other.pem' ? other : own,
    );
    final hosts = byName(vault), gate = hosts['gate']!;
    expect((hosts['a']!.jumpHostId, hosts['c']!.jumpHostId), (gate.id, gate.id));
    final otherGate = vault.entry<HostEntry>(hosts['b']!.jumpHostId)!;
    expect((otherGate.host, vault.entry<KeyEntry>(otherGate.keyId)!.name), ('gate', 'other.pem'));
  });

  test('proxies and tunnels come with their host', () async {
    final vault = await newVault([]);
    final password = testSecret();
    final proxy = ProxyConfig(kind: ProxyKind.http, host: 'proxy', port: 3128, username: 'me', password: password);
    const forward = (kind: ForwardKind.local, bindHost: '127.0.0.1', bindPort: 8080, destHost: 'db', destPort: 80);
    final result = await importAll(
      vault,
      ImportFound(
        hosts: [
          ImportedHost(alias: 'a', proxy: proxy, forwards: [forward]),
          ImportedHost(alias: 'b', proxy: proxy),
        ],
      ),
    );
    expect([...result.proxies, ...result.forwards], ['proxy:3128', 'a: 8080']);
    expect(vault.proxies.single.password, isNull, reason: 'passwords come only when asked for');
    expect(vault.hosts.map((h) => h.proxyId).toSet(), {vault.proxies.single.id});
    final rule = vault.forwards.single;
    expect((rule.hostId, rule.bindPort, rule.destHost, rule.destPort), (byName(vault)['a']!.id, 8080, 'db', 80));
  });

  test('this computer gives its configuration, what it includes, its known servers, and its other keys', () async {
    final home = await Directory.systemTemp.createTemp('tildeck-home');
    addTearDown(() => home.delete(recursive: true));
    final vault = await newVault([]);
    void write(String path, String text) => File('${home.path}/.ssh/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
    write('config', 'Include config.d/*.conf\nInclude ~/.ssh/gone\nHost a\n  IdentityFile ~/.ssh/id_named\n');
    write('config.d/2.conf', 'Host second\n');
    write('config.d/1.conf', 'Host first\n');
    write('config.d/notes.txt', 'Host never\n');
    write('id_named', await generateKey(KeyKind.ed25519, vault.crypto.sodium, 'named'));
    write('id_other', await generateKey(KeyKind.ed25519, vault.crypto.sodium, 'other'));
    write('id_other.pub', 'ssh-ed25519 AAAA other');
    write('known_hosts', 'x\n');
    final source = ImportSource(files: FakeFiles(), environment: {'HOME': home.path, 'USER': 'me'});
    final found = (await source.readComputer())!;
    expect(found.hosts.map((h) => h.alias), ['first', 'second', 'a']);
    expect(found.keys.map((k) => k.name), ['id_other'], reason: 'the key that a host names comes with the host');
    expect(found.unusable, [(name: '~/.ssh/gone', issue: ImportIssue.includeMissing)]);
    expect(found.knownHosts, isNotNull);
  });

  test("only this computer's own configuration signs in as this computer's user", () async {
    final home = await Directory.systemTemp.createTemp('tildeck-home');
    addTearDown(() => home.delete(recursive: true));
    File('${home.path}/.ssh/config')
      ..createSync(recursive: true)
      ..writeAsStringSync('Host web\n  ProxyJump gate.test\n');
    final files = FakeFiles(picked: fileOf('hosts.csv', 'name,host,group\nswitch,10.0.0.2,Office\n'));
    final source = ImportSource(files: files, environment: {'HOME': home.path, 'USER': 'me'});
    final vault = await newVault([const GroupEntry(id: 'g', name: 'Office', username: 'office')]);
    await importAll(vault, (await source.readComputer())!);
    await importAll(vault, (await source.pickFile())!);
    expect(vault.hosts.map((h) => (h.name, h.username)).toSet(), {('web', 'me'), ('gate.test', 'me'), ('switch', '')});
    expect(SignIn.of(vault, byName(vault)['switch']!).username, 'office');
  });

  test('a session without a username is saved already when its address is, whoever signs in there', () async {
    final vault = await newVault([const HostEntry(id: 'h', name: 'web', host: 'web.test', username: 'deploy')]);
    final result = await importAll(
      vault,
      ImportFound(
        hosts: [ImportedHost(alias: 'web', hostName: 'web.test')],
      ),
      only: const {},
    );
    expect(result.alreadySaved, ['web']);
  });

  test('a host without a key file is linked to the first default key of this computer', () async {
    final home = await Directory.systemTemp.createTemp('tildeck-home');
    addTearDown(() => home.delete(recursive: true));
    final vault = await newVault([]);
    void write(String path, String text) => File('${home.path}/.ssh/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
    write('config', 'Host web\n  ForwardAgent yes\n');
    for (final name in ['id_ecdsa', 'id_ed25519']) {
      write(name, await generateKey(KeyKind.ed25519, vault.crypto.sodium, name));
    }
    final source = ImportSource(files: FakeFiles(), environment: {'HOME': home.path, 'USER': 'me'});
    final found = (await source.readComputer())!;
    expect(found.keys.map((k) => k.name), ['id_ecdsa', 'id_ed25519']);
    final result = await importAll(vault, found, readKeyFile: source.readKeyFile);
    expect(result.keys, ['id_ecdsa', 'id_ed25519'], reason: 'each key once');
    final web = vault.hosts.single;
    expect((vault.entry<KeyEntry>(web.keyId)!.name, web.agentForwarding), ('id_ecdsa', false));
    expect(result.agentForwardingLeftOff, ['web']);
  });

  test('an imported host never forwards the agent, whether its file or its group would turn that on', () async {
    final vault = await newVault([const GroupEntry(id: 'g', name: 'Work', agentForwarding: true)]);
    ImportedHost inWork(String alias, {bool? agentForwarding, List<String> jumps = const []}) =>
        ImportedHost(alias: alias, group: 'Work', agentForwarding: agentForwarding, jumps: jumps);
    final result = await importAll(
      vault,
      ImportFound(
        hosts: [
          ImportedHost(alias: 'elsewhere'),
          ImportedHost(alias: 'asks', agentForwarding: true),
          ImportedHost(alias: 'console', group: 'Work', telnet: true),
          inWork('refuses', agentForwarding: false, jumps: ['gate']),
          inWork('silent'),
          inWork('gate', agentForwarding: false),
        ],
      ),
      only: const {'elsewhere', 'asks', 'console', 'refuses', 'silent'},
    );
    expect(
      {for (final host in vault.hosts) host.name: SessionSettings.of(vault, host).agentForwarding},
      {
        for (final name in const ['elsewhere', 'asks', 'console', 'refuses', 'silent', 'gate']) name: false,
      },
    );
    expect(byName(vault)['elsewhere']!.agentForwarding, isNull);
    expect(result.agentForwardingLeftOff, ['asks', 'silent']);
  });

  test('a protected key is asked about once, and is kept with or without its passphrase', () async {
    final vault = await newVault([]);
    final passphrase = testSecret();
    final pem = await generateKey(KeyKind.ed25519, vault.crypto.sodium, 'k', passphrase: passphrase);
    for (final save in [true, false]) {
      final asked = <String>[];
      final vault = await newVault([]);
      await importFound(
        vault,
        ImportFound(
          hosts: [
            for (final alias in ['a', 'b']) ImportedHost(alias: alias, identityFiles: const ['~/.ssh/id_rsa']),
          ],
        ),
        hosts: {'a', 'b'},
        keys: {},
        readKeyFile: (_) async => pem,
        unlockKey: (name, _) async {
          asked.add(name);
          return (passphrase: passphrase, save: save);
        },
      );
      expect(asked, ['id_rsa']);
      final key = vault.keys.single;
      expect(vault.hosts.map((host) => host.keyId).toSet(), {key.id});
      expect(key.passphrase == (save ? passphrase : null), isTrue);
      expect(KeyPassphrases.of(vault)[key] == passphrase, isTrue, reason: 'not asked again until the vault locks');
    }
  });

  for (final (name, add) in <(String, Future<Object> Function(PersonalVault vault, String pem, String passphrase))>[
    (
      'an import',
      (vault, pem, passphrase) => importFound(
        vault,
        ImportFound(keys: [ImportedKey('work', pem)]),
        hosts: {},
        keys: {'work'},
        readKeyFile: (_) async => null,
        unlockKey: (_, _) async => (passphrase: passphrase, save: false),
      ),
    ),
    (
      'adding a key',
      (vault, pem, passphrase) => addKey(vault, name: 'work', pem: pem, passphrase: passphrase, savePassphrase: false),
    ),
  ]) {
    test('a passphrase that is not saved is forgotten when the vault locks while $name is written', () async {
      final password = testSecret(), passphrase = testSecret();
      final vault = await newVault([], password: password);
      final pem = await generateKey(KeyKind.ed25519, vault.crypto.sodium, 'k', passphrase: passphrase);
      await IOOverrides.runZoned(
        () => add(vault, pem, passphrase),
        createFile: (path) {
          if (path.endsWith('.tmp')) vault.lock();
          return Zone.root.run(() => File(path));
        },
      );
      expect(vault.status, VaultStatus.locked);
      expect(await vault.unlock(password), isTrue);
      expect(KeyPassphrases.of(vault)[vault.keys.single] == null, isTrue);
    });
  }

  test('a protected key that is left out is asked about once, also when a host uses it', () async {
    final home = await Directory.systemTemp.createTemp('tildeck-home');
    addTearDown(() => home.delete(recursive: true));
    final vault = await newVault([]);
    void write(String path, String text) => File('${home.path}/.ssh/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
    write('config', 'Host web\n');
    write('id_rsa', await generateKey(KeyKind.ed25519, vault.crypto.sodium, 'k', passphrase: testSecret()));
    final source = ImportSource(files: FakeFiles(), environment: {'HOME': home.path, 'USER': 'me'});
    final asked = <String>[];
    final result = await importFound(
      vault,
      (await source.readComputer())!,
      hosts: {'web'},
      keys: {'id_rsa'},
      readKeyFile: source.readKeyFile,
      unlockKey: (name, _) async {
        asked.add(name);
        return null;
      },
    );
    expect(asked, ['id_rsa']);
    expect(result.unusable, [(name: 'id_rsa', issue: ImportIssue.keyUnreadable)]);
    expect(vault.hosts.single.keyId, isNull);
  });

  test('a gateway user with an @ in the name does not change the address of the gateway', () async {
    final vault = await newVault([]);
    await importAll(
      vault,
      ImportFound(
        hosts: [
          ImportedHost(alias: 'web', jumps: const ['ops@corp.test@gate.test:2222']),
        ],
      ),
    );
    final gate = vault.entry<HostEntry>(byName(vault)['web']!.jumpHostId)!;
    expect((gate.username, gate.host, gate.port), ('ops@corp.test', 'gate.test', 2222));
  });

  test('a configuration never makes the computer read from a network share its author chose', () async {
    final home = await Directory.systemTemp.createTemp('tildeck-home');
    addTearDown(() => home.delete(recursive: true));
    File('${home.path}/share').writeAsStringSync('Host shared\n');
    Directory('${home.path}/.ssh').createSync();
    final shares = ['/${home.path}/share', '/${home.path}/shar?', r'\\server\share\x', r'\??\UNC\server\share\x'];
    final source = ImportSource(
      files: FakeFiles(picked: fileOf('config', [for (final share in shares) 'Include "$share"\n'].join())),
      environment: {'HOME': home.path, 'USER': 'me'},
    );
    final found = (await source.pickFile())!;
    expect(found.hosts, isEmpty);
    expect(found.unusable, [for (final share in shares) (name: share, issue: ImportIssue.includeMissing)]);
    expect(await source.readKeyFile(shares.first), isNull);
    expect(await source.readKeyFile('~/share'), isNotNull);
  });

  Future<void> open(WidgetTester tester, PersonalVault vault, ImportSource source) async {
    await tester.pumpWidget(
      localized(
        Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showImportHosts(context, vault, source: source),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
  }

  Future<void> appears(WidgetTester tester, String key) async {
    for (var i = 0; i < 1000 && byKey(key).evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pumpAndSettle();
  }

  testWidgets('the import lists the hosts, leaves out saved ones, and says what it did', (tester) async {
    tester.window(const Size(1200, 1600));
    final home = (await tester.runAsync(() => Directory.systemTemp.createTemp('tildeck-home')))!;
    addTearDown(() => home.delete(recursive: true));
    File('${home.path}/.ssh/config')
      ..createSync(recursive: true)
      ..writeAsStringSync('$config\nHost db\n  ForwardAgent yes\n');
    final vault = await tester.vaultWith([
      const HostEntry(id: 'h1', name: 'Bastion', host: 'bastion.example.com', port: 2222, username: 'jump'),
    ]);
    final source = ImportSource(files: FakeFiles(), environment: {'HOME': home.path, 'USER': 'local'});
    await open(tester, vault, source);
    await appears(tester, 'import-db');
    expect(find.text('Already saved'), findsOneWidget, reason: 'bastion is saved');
    expect(find.text('Import 3 hosts'), findsOneWidget);
    await tester.tapKey('import-web-02');
    expect(find.text('Import 2 hosts'), findsOneWidget);
    await tester.tap(byKey('importHostsConfirm'));
    await appears(tester, 'importResult');
    expect(find.text('2 hosts added'), findsOneWidget);
    expect(find.text('\u2068web-01\u2069, \u2068db\u2069'), findsOneWidget);
    expect(find.text('\u2068other\u2069'), findsOneWidget, reason: 'the jump host it had to create');
    expect(find.text('\u2068bastion\u2069'), findsOneWidget, reason: 'the one already saved');
    expect(find.text('Agent forwarding was left off for 1 host'), findsOneWidget);
    expect(find.textContaining('\u2068~/.ssh/id_rsa'), findsOneWidget, reason: 'the key file that is not there');
    await tester.tapKey('importDone');
    expect(vault.hosts.map((h) => h.name).toSet(), {'Bastion', 'web-01', 'db', 'other'});
  });

  testWidgets('a Telnet host can be imported beside an SSH host with the same details', (tester) async {
    tester.window(const Size(360, 740));
    final vault = await tester.vaultWith([
      const HostEntry(id: 'h', name: 'router', host: '10.0.0.1', port: 2323, username: 'admin'),
    ]);
    final source = ImportSource(
      files: FakeFiles(
        picked: fileOf('hosts.csv', 'name,host,port,username,protocol\nConsole,10.0.0.1,2323,admin,telnet\n'),
      ),
      environment: const {},
    );
    await open(tester, vault, source);
    await appears(tester, 'importEmpty');
    await tester.tapKey('importPickFile');
    expect(find.text('Already saved'), findsNothing);
    await tester.tap(byKey('importHostsConfirm'));
    await appears(tester, 'importResult');
    expect({for (final h in vault.hosts) h.name: h.isTelnet}, {'router': false, 'Console': true});
  });

  testWidgets('on the phone a chosen file is imported, asking about its passwords', (tester) async {
    tester.window(const Size(360, 740));
    final password = testSecret();
    final vault = await tester.vaultWith([]);
    final source = ImportSource(
      files: FakeFiles(picked: fileOf('hosts.csv', 'name;host;password\nWeb;web.example.com;$password\n')),
      environment: const {},
    );
    await open(tester, vault, source);
    await appears(tester, 'importEmpty');
    await tester.tapKey('importPickFile');
    expect(byKey('import-Web'), findsOneWidget);
    expect(find.textContaining(password), findsNothing);
    await tester.scrollUntilVisible(byKey('importPasswords'), 100);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(byKey('importPasswords')).value, isFalse);
    await tester.tapKey('importPasswords');
    await tester.tap(byKey('importHostsConfirm'));
    await appears(tester, 'importResult');
    expect(vault.hosts.single.password == password, isTrue);
  });

  testWidgets('a write that fails during an import says so, and trying again adds everything', (tester) async {
    tester.window(const Size(1200, 1600));
    final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('tildeck-full')))!;
    addTearDown(() => dir.delete(recursive: true));
    final vault = (await tester.runAsync(() async {
      final vault = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
      await vault.load();
      await vault.create(testSecret());
      return vault;
    }))!;
    final source = ImportSource(
      files: FakeFiles(picked: fileOf('hosts.csv', 'name,host\nweb,web.test\ndb,db.test\n')),
      environment: const {},
    );
    await open(tester, vault, source);
    await appears(tester, 'importEmpty');
    await tester.tap(byKey('importPickFile'));
    await appears(tester, 'import-web');
    final fullDisk = Directory('${dir.path}/vault.json.$pid.tmp')..createSync();
    await tester.tap(byKey('importHostsConfirm'));
    await appears(tester, 'importProblem');
    expect(vault.hosts, isEmpty, reason: 'nothing that is not on the disk is shown as saved');
    expect(find.text('Already saved'), findsNothing);
    fullDisk.deleteSync();
    await tester.tap(byKey('importHostsConfirm'));
    await appears(tester, 'importResult');
    expect(find.text('2 hosts added'), findsOneWidget);
    expect(vault.hosts, hasLength(2));
  });

  testWidgets('a protected key is unlocked on the import page, and stays out when that is refused', (tester) async {
    tester.window(const Size(1200, 1600));
    final vault = await tester.vaultWith([]);
    final passphrase = testSecret();
    final pem = (await tester.runAsync(
      () => generateKey(KeyKind.ed25519, vault.crypto.sodium, 'k', passphrase: passphrase),
    ))!;
    final source = ImportSource(
      files: FakeFiles(picked: fileOf('work', pem)),
      environment: const {},
    );
    await open(tester, vault, source);
    await appears(tester, 'importEmpty');
    await tester.tap(byKey('importPickFile'));
    await appears(tester, 'importKey-work');
    await tester.tap(byKey('importHostsConfirm'));
    await appears(tester, 'askKeyPassphrase');
    await tester.type('askKeyPassphrase', passphrase);
    await tester.tap(byKey('useKeyPassphrase'));
    await appears(tester, 'importResult');
    expect(vault.keys.single.name, 'work');
    expect(vault.keys.single.passphrase == passphrase, isTrue);

    await tester.tapKey('importDone');
    await tester.runAsync(() => vault.delete(vault.keys.single.id));
    await open(tester, vault, source);
    await appears(tester, 'importEmpty');
    await tester.tap(byKey('importPickFile'));
    await appears(tester, 'importKey-work');
    await tester.tap(byKey('importHostsConfirm'));
    await appears(tester, 'noKeyPassphrase');
    await tester.tap(byKey('noKeyPassphrase'));
    await appears(tester, 'importResult');
    expect(vault.keys, isEmpty);
    expect(find.text('\u2068work\u2069'), findsOneWidget, reason: 'named as left out');
  });

  testWidgets('the import page reads Termius when it is on this computer', (tester) async {
    tester.window(const Size(1200, 1600));
    final vault = await tester.vaultWith([]);
    final termius = TermiusData(vault.crypto.sodium)
      ..add('snippets', {'label': 'Top', 'script': 'htop'})
      ..identity('admin', label: 'Office', password: testSecret(), isVisible: true)
      ..host('web', '10.0.0.1');
    final home = (await tester.runAsync(() => Directory.systemTemp.createTemp('tildeck-appdata')))!;
    addTearDown(() => home.delete(recursive: true));
    var isOpen = true;
    ImportSource source(String appData) => ImportSource(
      environment: {'APPDATA': appData},
      readTermiusIn: (folder) async => isOpen ? throw const FormatException('open') : termius.found(),
    );
    Directory('${home.path}/Termius/IndexedDB').createSync(recursive: true);

    await open(tester, vault, source('${home.path}/elsewhere'));
    await appears(tester, 'importEmpty');
    expect(byKey('importTermius'), findsNothing);
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();

    await open(tester, vault, source(home.path));
    await appears(tester, 'importEmpty');
    await tester.tapKey('importTermius');
    await appears(tester, 'importProblem');
    expect(find.textContaining('Close Termius'), findsOneWidget);
    isOpen = false;
    await tester.tapKey('importTermius');
    await appears(tester, 'import-web');
    expect(byKey('importIdentity-Office'), findsOneWidget);
    expect(find.text('Import 1 snippet too'), findsOneWidget);
    expect(find.textContaining('plain text'), findsNothing);
    await tester.tapKey('import-web');
    await tester.tap(byKey('importHostsConfirm'));
    await appears(tester, 'importResult');
    expect(vault.hosts, isEmpty);
    expect((vault.identities.single.name, vault.snippets.single.name), ('Office', 'Top'));
    expect(find.text('Nothing was added.'), findsNothing);
  });

  testWidgets('of files dropped together, one that cannot be used is named and the others are still offered', (
    tester,
  ) async {
    tester.window(const Size(1200, 1600));
    final vault = await tester.vaultWith([]);
    final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('tildeck-drop')))!;
    addTearDown(() => dir.delete(recursive: true));
    final protected = zipOf('MobaXterm.ini', '[Bookmarks]');
    protected[6] |= 1;
    final files = {
      'hosts.csv': utf8.encode('name,host\nweb,web.test\n'),
      'backup.zip': protected,
      'notes.txt': utf8.encode('buy milk'),
      for (final folder in ['a', 'b'])
        '$folder/id_rsa': utf8.encode(
          (await tester.runAsync(() => generateKey(KeyKind.ed25519, vault.crypto.sodium, folder)))!,
        ),
    };
    final paths = [
      for (final MapEntry(key: name, value: bytes) in files.entries)
        (File('${dir.path}/$name')
              ..createSync(recursive: true)
              ..writeAsBytesSync(bytes))
            .path,
    ];
    await open(tester, vault, const ImportSource(environment: {}));
    await appears(tester, 'importEmpty');
    tester.widget<FileDrop>(find.byType(FileDrop)).onDropped!(paths);
    await appears(tester, 'import-web');
    expect(byKey('import-web'), findsOneWidget);
    expect(find.text('\u2068backup.zip\u2069'), findsOneWidget);
    expect(find.text('\u2068notes.txt\u2069'), findsOneWidget);
    expect(byKey('importKey-id_rsa'), findsOneWidget);
    expect(byKey('importKey-id_rsa (2)'), findsOneWidget);
  });

  testWidgets('a protected MobaXterm backup opens with its password', (tester) async {
    tester.window(const Size(360, 740));
    final vault = await tester.vaultWith([]);
    final password = testSecret();
    final backup = lockedZipOf('MobaXterm.ini', sessions, password);
    final source = ImportSource(
      files: FakeFiles(picked: PickedFile('my.mobaconf', null, () => Stream.value(backup))),
      environment: const {},
    );
    await open(tester, vault, source);
    await appears(tester, 'importEmpty');
    await tester.tap(byKey('importPickFile'));
    await appears(tester, 'backupPassword');
    await tester.type('backupPassword', testSecret());
    await tester.ensureVisible(byKey('openBackup'));
    await tester.pumpAndSettle();
    await tester.tapKey('openBackup');
    for (var i = 0; i < 500 && find.textContaining('did not open').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    expect(find.textContaining('did not open'), findsOneWidget);
    await tester.type('backupPassword', password);
    await tester.ensureVisible(byKey('openBackup'));
    await tester.pumpAndSettle();
    await tester.tapKey('openBackup');
    await appears(tester, 'import-web02');
    await tester.tap(byKey('importHostsConfirm'));
    await appears(tester, 'importResult');
    expect(vault.hosts.map((h) => h.name), containsAll(['Router', 'web01', 'web02']));
  });

  testWidgets('without a folder of its own the phone starts with choosing a file', (tester) async {
    tester.window(const Size(360, 740));
    final vault = await tester.vaultWith([]);
    await open(tester, vault, const PhoneSource());
    await tester.pumpAndSettle();
    expect(byKey('importPickFile'), findsOneWidget);
    expect(find.textContaining('.ssh)'), findsNothing);
    expect(byKey('importEmpty'), findsNothing, reason: 'nothing was read yet');
    expect(find.textContaining('spreadsheet').hitTestable(), findsWidgets);
  });

  testWidgets('the template is saved so that a spreadsheet opens it', (tester) async {
    tester.window(const Size(360, 1200));
    final folder = (await tester.runAsync(() => Directory.systemTemp.createTemp('tildeck-template')))!;
    addTearDown(() => folder.delete(recursive: true));
    final vault = await tester.vaultWith([]);
    await open(
      tester,
      vault,
      ImportSource(
        files: FakeFiles(folder: folder),
        environment: const {},
      ),
    );
    await appears(tester, 'importEmpty');
    await tester.openPart('importSheet');
    await tester.tap(byKey('importTemplate'));
    await appears(tester, 'csvSaved');
    final bytes = File('${folder.path}/tildeck-hosts-template.csv').readAsBytesSync();
    expect(bytes.take(3), [0xef, 0xbb, 0xbf]);
  });

  testWidgets('hosts are exported as an Ansible inventory without their passwords', (tester) async {
    tester.window(const Size(360, 1200));
    final folder = (await tester.runAsync(() => Directory.systemTemp.createTemp('tildeck-inventory')))!;
    addTearDown(() => folder.delete(recursive: true));
    final host = sampleHost('web', group: 'Production');
    final vault = await tester.vaultWith([host]);
    await open(
      tester,
      vault,
      ImportSource(
        files: FakeFiles(folder: folder),
        environment: const {},
      ),
    );
    await appears(tester, 'importEmpty');
    await tester.ensureVisible(byKey('exportHostsAnsible'));
    await tester.tap(byKey('exportHostsAnsible'));
    await appears(tester, 'csvSaved');
    final inventory = File('${folder.path}/tildeck-hosts.ini').readAsStringSync();
    expect(inventory, startsWith('web ansible_host=web.example.com'));
    expect(inventory, contains('[Production]'));
    expect(inventory.contains(host.password!), isFalse);
  });
}
