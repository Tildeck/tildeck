import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';
import 'package:tildeck/ssh/host_os.dart';
import 'package:tildeck/ssh/keys.dart';
import 'package:tildeck/ssh/ssh_connector.dart' show ConnectionProtocol;
import 'package:tildeck/termius/indexed_db.dart';
import 'package:tildeck/termius/termius_data.dart';
import 'package:tildeck/termius/termius_import.dart';
import 'package:tildeck/vault/host_import.dart';
import 'package:tildeck/vault/host_settings.dart';
import 'package:tildeck/vault/imported_host.dart';
import 'package:tildeck/vault/key_passphrases.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';

import 'hosts_support.dart';
import 'test_secrets.dart';

Map<String, Object?> ref(int row) => {'id': null, 'local_id': row};

class TermiusData {
  TermiusData(this.sodium) : _key = SecureKey.fromList(sodium, Uint8List.fromList(testBytes(32)));

  final SodiumSumo sodium;
  final SecureKey _key;
  final rows = <String, List<StoredRow>>{};

  String sealed(String text, {SecureKey? key}) {
    final box = sodium.crypto.secretBox;
    final nonce = Uint8List.fromList(testBytes(box.nonceBytes));
    final closed = box.easy(message: utf8.encode(text), nonce: nonce, key: key ?? _key);
    return base64.encode([4, 1, ...nonce, ...closed]);
  }

  String ofAnotherKey(String text) => sealed(text, key: SecureKey.fromList(sodium, Uint8List.fromList(testBytes(32))));

  int add(String store, Map<String, Object?> fields, {String status = 'SYNCHRONIZED'}) {
    final stored = rows[store] ??= [];
    stored.add((key: stored.length + 1, fields: {'status': status, ...fields}));
    return stored.length;
  }

  int host(String label, String address, {int? config, int? group, Map<String, Object?> more = const {}}) =>
      add('hosts', {
        'label': sealed(label),
        'address': sealed(address),
        'backspace': 'default',
        'os_name': '',
        'ssh_config': config == null ? null : ref(config),
        'telnet_config': null,
        'group': group == null ? null : ref(group),
        ...more,
      });

  int config({num? port, int? identity, Map<String, Object?> more = const {}}) =>
      add('ssh_configs', {'port': port, 'identity': identity == null ? null : ref(identity), ...more});

  int identity(String username, {String label = '', String password = '', int? key, bool isVisible = false}) =>
      add('ssh_identities', {
        'label': sealed(label),
        'username': sealed(username),
        'password': sealed(password),
        'ssh_key': key == null ? null : ref(key),
        'is_visible': isVisible,
      });

  int key(String label, String text, {String passphrase = ''}) =>
      add('keys', {'label': sealed(label), 'private_key': sealed(text), 'passphrase': sealed(passphrase)});

  ImportFound found() => termiusFound(rows, open: (field) => openTermiusField(sodium, _key, field));
}

void main() {
  late PersonalVault vault;
  late TermiusData termius;

  setUp(() async {
    vault = await newVault([]);
    termius = TermiusData(vault.crypto.sodium);
  });

  Future<ImportResult> importAll(
    ImportFound found, {
    Set<String>? only,
    bool passwords = false,
    bool snippets = true,
    UnlockKey? unlockKey,
  }) => importFound(
    vault,
    found,
    hosts: only ?? {for (final host in found.hosts) host.alias},
    keys: {for (final key in looseKeys(vault, found)) key.name},
    identities: {for (final identity in looseIdentities(vault, found)) identity.name},
    snippets: snippets,
    passwords: passwords,
    readKeyFile: (path) async => fail('no key of Termius is a file'),
    unlockKey: unlockKey ?? (_, _) async => null,
  );

  HostEntry saved(String name) => vault.hosts.singleWhere((host) => host.name == name);

  test('a host comes with everything Termius keeps for it', () async {
    final password = testSecret();
    final region = termius.add('groups', {'label': termius.sealed('Europe'), 'parent_group': null});
    final group = termius.add('groups', {'label': termius.sealed('Web'), 'parent_group': ref(region)});
    final package = termius.add('snippets_packages', {'label': termius.sealed('Tools')});
    final snippet = termius.add('snippets', {
      'label': termius.sealed('Top'),
      'script': termius.sealed('htop'),
      'package': ref(package),
    });
    final host = termius.host(
      'web',
      '10.0.0.1',
      group: group,
      config: termius.config(
        port: 2222.0,
        identity: termius.identity('root', password: password),
        more: {
          'agent_forwarding': true,
          'use_mosh': true,
          'startup_snippet': ref(snippet),
          'env_variables': termius.sealed('{"LANG":"C.UTF-8"}'),
        },
      ),
      more: {'backspace': 'legacy', 'os_name': 'ubuntu'},
    );
    final tag = termius.add('tags', {'label': termius.sealed('live')});
    termius.add('tag_hosts', {'host': ref(host), 'tag': ref(tag)});

    final result = await importAll(termius.found(), passwords: true);
    expect(result.unusable, isEmpty);
    final web = saved('web');
    expect((web.host, web.port, web.username, web.group), ('10.0.0.1', 2222, 'root', 'Europe/Web'));
    expect(web.password == password, isTrue);
    expect(
      [web.tags, web.os, web.env],
      [
        ['live'],
        HostOs.ubuntu,
        {'LANG': 'C.UTF-8'},
      ],
    );
    expect((web.agentForwarding, web.mosh, web.backspaceIsCtrlH), (false, true, true));
    expect(result.agentForwardingLeftOff, ['web']);
    final startup = vault.entry<SnippetEntry>(web.startupSnippetId)!;
    expect((startup.name, startup.command, startup.folder), ('Top', 'htop', 'Tools'));
  });

  test('a row that was deleted in Termius does not come back, nor does what points to it', () async {
    final group = termius.add('groups', {'label': termius.sealed('Old')}, status: 'DELETE_FAILED');
    termius.host('gone', '10.0.0.1', more: {'status': 'DELETE_FAILED'});
    termius.host('here', '10.0.0.2', group: group);
    final found = termius.found();
    expect([for (final host in found.hosts) (host.alias, host.group)], [('here', '')]);
    expect(found.unusable, isEmpty);
  });

  test('what a host does not set comes from the nearest group that does', () async {
    final outer = termius.add('groups', {
      'label': termius.sealed('Outer'),
      'ssh_config': ref(termius.config(port: 2022, identity: termius.identity('outer'))),
    });
    final inner = termius.add('groups', {
      'label': termius.sealed('Inner'),
      'parent_group': ref(outer),
      'ssh_config': ref(termius.config(identity: termius.identity('inner'))),
    });
    termius.host('a', '10.0.0.1', group: inner, config: termius.config());
    termius.host(
      'b',
      '10.0.0.2',
      group: inner,
      config: termius.config(port: 22, identity: termius.identity('own')),
    );
    await importAll(termius.found());
    expect((saved('a').port, saved('a').username), (2022, 'inner'));
    expect((saved('b').port, saved('b').username), (22, 'own'));
    expect(vault.groups.where((group) => !group.isOnlyAName), isEmpty);
  });

  test('an identity linked from the table beside the settings is used too', () async {
    final config = termius.config();
    termius.host('web', '10.0.0.1', config: config);
    termius.add('ssh_config_identities', {'ssh_config': ref(config), 'identity': ref(termius.identity('linked'))});
    await importAll(termius.found());
    expect(saved('web').username, 'linked');
  });

  test('an identity of the keychain is one identity for all its hosts, and one no host uses can be chosen', () async {
    final password = testSecret();
    final shared = termius.identity('admin', label: 'Office', password: password, isVisible: true);
    termius
      ..identity('backup', label: 'Spare', isVisible: true)
      ..identity('hidden')
      ..host('a', '10.0.0.1', config: termius.config(identity: shared))
      ..host('b', '10.0.0.2', config: termius.config(identity: shared));
    final found = termius.found();
    expect([for (final identity in found.identities) identity.name], ['Spare']);
    final result = await importAll(found, passwords: true);
    expect(result.identities.toSet(), {'Office', 'Spare'});
    final office = vault.identities.singleWhere((identity) => identity.name == 'Office');
    expect(office.password == password, isTrue);
    expect({saved('a').identityId, saved('b').identityId}, {office.id});
    expect(SignIn.of(vault, saved('a')).username, 'admin');
  });

  test('a saved password is given to a new host only when passwords are imported', () async {
    final password = testSecret();
    final shared = termius.identity('admin', label: 'Office', password: password, isVisible: true);
    termius
      ..host('a', '10.0.0.1', config: termius.config(identity: shared))
      ..host('b', '10.0.0.2', config: termius.config(identity: shared))
      ..host('c', '10.0.0.3', config: termius.config(identity: shared));
    await importAll(termius.found(), only: {'a'}, passwords: true);
    await importAll(termius.found(), only: {'b'});
    await importAll(termius.found(), only: {'c'}, passwords: true);
    expect(SignIn.of(vault, saved('b')).password, isNull);
    expect(saved('c').identityId, saved('a').identityId);
    expect(vault.identities, hasLength(2));
  });

  test('the password of an identity can be brought by a later import', () async {
    final password = testSecret();
    termius.identity('admin', label: 'Office', password: password, isVisible: true);
    await importAll(termius.found());
    expect((await importAll(termius.found())).addedNothing, isTrue);
    await importAll(termius.found(), passwords: true);
    expect([for (final identity in vault.identities) identity.password == password], [false, true]);
    expect((await importAll(termius.found(), passwords: true)).addedNothing, isTrue);
  });

  test('two jump hosts with the same address stay two', () async {
    final gates = [
      for (final label in ['a', 'b']) termius.host(label, '10.0.0.1'),
    ];
    for (final (i, gate) in gates.indexed) {
      final config = termius.config();
      termius
        ..host('web$i', '10.0.1.$i', config: config)
        ..add('host_chains', {
          'ssh_config': ref(config),
          'hosts_chain': [ref(gate)],
        });
    }
    final result = await importAll(termius.found(), only: {'web0', 'web1'});
    expect(result.jumpHosts, ['a', 'b']);
    expect([saved('web0').jumpHostId, saved('web1').jumpHostId], [saved('a').id, saved('b').id]);
  });

  test('a startup snippet stays behind with the other snippets', () async {
    final snippet = termius.add('snippets', {'label': termius.sealed('Top'), 'script': termius.sealed('htop')});
    termius.host('web', '10.0.0.1', config: termius.config(more: {'startup_snippet': ref(snippet)}));
    await importAll(termius.found(), snippets: false);
    expect(saved('web').startupSnippetId, isNull);
    expect(vault.snippets, isEmpty);
  });

  test('a startup snippet that is gone does not run the one of the group instead', () async {
    final snippet = termius.add('snippets', {'label': termius.sealed('Group'), 'script': termius.sealed('reboot')});
    final group = termius.add('groups', {
      'label': termius.sealed('Web'),
      'ssh_config': ref(termius.config(more: {'startup_snippet': ref(snippet)})),
    });
    termius
      ..host(
        'own',
        '10.0.0.1',
        group: group,
        config: termius.config(more: {'startup_snippet': ref(99)}),
      )
      ..host('inherits', '10.0.0.2', group: group);
    final found = termius.found();
    expect([for (final host in found.hosts) host.startupSnippet?.command], [null, 'reboot']);
  });

  test('what cannot be read is counted once, for however many hosts use it', () async {
    final group = termius.add('groups', {
      'label': termius.sealed('Web'),
      'ssh_config': ref(termius.config(more: {'env_variables': termius.ofAnotherKey('{}')})),
    });
    termius
      ..host('a', '10.0.0.1', group: group)
      ..host('b', '10.0.0.2', group: group);
    expect(termius.found().unusable, [(name: 'Termius (1)', issue: ImportIssue.termiusUnreadable)]);
  });

  test('a host that cannot be read is no jump host for another', () async {
    final group = termius.add('groups', {'label': termius.ofAnotherKey('team')});
    final gate = termius.host('gate', '10.0.0.1', group: group);
    final config = termius.config();
    termius
      ..host('web', '10.0.0.2', config: config)
      ..add('host_chains', {
        'ssh_config': ref(config),
        'hosts_chain': [ref(gate)],
      });
    final found = termius.found();
    expect([for (final host in found.hosts) (host.alias, host.jumps.length)], [('web', 0)]);
    expect(found.unusable.toSet(), {
      (name: 'web', issue: ImportIssue.proxyKind),
      (name: 'Termius (1)', issue: ImportIssue.termiusUnreadable),
    });
  });

  group('a protected key', () {
    late String passphrase;

    Future<void> withKey() async {
      passphrase = testSecret();
      final text = await generateKey(KeyKind.ed25519, termius.sodium, 'work', passphrase: passphrase);
      final key = termius.key('work', text, passphrase: passphrase);
      termius.host(
        'web',
        '10.0.0.1',
        config: termius.config(identity: termius.identity('me', key: key)),
      );
    }

    test('comes with its passphrase when passwords are imported', () async {
      await withKey();
      final found = termius.found();
      expect(found.hasPasswords, isTrue);
      expect(found.keys, isEmpty, reason: 'it comes with its host');
      await importAll(found, passwords: true, unlockKey: (_, _) async => fail('nothing to ask'));
      expect(vault.keys.single.passphrase == passphrase, isTrue);
      expect(saved('web').keyId, vault.keys.single.id);
    });

    test('that was skipped can be chosen in a later import, though its host is already saved', () async {
      await withKey();
      await importAll(termius.found());
      expect((vault.keys.length, vault.hosts.length), (0, 1));
      await importAll(termius.found(), unlockKey: (_, _) async => (passphrase: passphrase, save: true));
      expect((vault.keys.single.name, vault.hosts.length), ('work', 1));
    });

    test('is asked about when they are not', () async {
      await withKey();
      await importAll(
        termius.found(),
        unlockKey: (name, _) async {
          expect(name, 'work');
          return (passphrase: passphrase, save: false);
        },
      );
      expect(vault.keys.single.passphrase, isNull);
      expect(KeyPassphrases.of(vault)[vault.keys.single] == passphrase, isTrue);
    });
  });

  test('jump hosts keep their order, and one that was not chosen comes with its own settings', () async {
    final office = termius.identity('jump', label: 'Jump', isVisible: true);
    final outer = termius.host(
      'outer',
      '10.0.0.1',
      config: termius.config(identity: office, more: {'env_variables': termius.sealed('{"A":"1"}')}),
    );
    final inner = termius.host('inner', '10.0.0.2', config: termius.config());
    termius.add('pf_rules', {'host': ref(outer), 'pf_type': 'Dynamic Rule', 'local_port': 1080});
    final config = termius.config();
    termius
      ..host('web', '10.0.0.3', config: config)
      ..add('host_chains', {
        'ssh_config': ref(config),
        'hosts_chain': [ref(outer), ref(inner)],
      });
    final result = await importAll(termius.found(), only: {'web'});
    expect(result.jumpHosts, ['outer', 'inner']);
    expect(saved('web').jumpHostIds, [saved('outer').id, saved('inner').id]);
    expect(saved('outer').env, {'A': '1'});
    expect(vault.forwards.single.hostId, saved('outer').id);
    expect(vault.entry<IdentityEntry>(saved('outer').identityId)!.name, 'Jump');
  });

  test('port forwarding rules of all three kinds come with their host', () async {
    final host = termius.host('web', '10.0.0.1', config: termius.config());
    void rule(String kind, int listen, {String to = '', int port = 0, String bind = ''}) => termius.add('pf_rules', {
      'label': termius.sealed('rule'),
      'host': ref(host),
      'pf_type': kind,
      'bound_address': bind,
      'local_port': listen,
      'hostname': termius.sealed(to),
      'remote_port': port,
    });
    rule('Local Rule', 8080, to: 'db', port: 5432);
    rule('Remote Rule', 9090, to: 'localhost', port: 80, bind: '0.0.0.0');
    rule('Dynamic Rule', 1080);
    rule('Local Rule', 8081);
    final found = termius.found();
    expect(found.hosts.single.forwards, [
      (kind: ForwardKind.local, bindHost: '127.0.0.1', bindPort: 8080, destHost: 'db', destPort: 5432),
      (kind: ForwardKind.remote, bindHost: '0.0.0.0', bindPort: 9090, destHost: 'localhost', destPort: 80),
      (kind: ForwardKind.dynamic, bindHost: '127.0.0.1', bindPort: 1080, destHost: '', destPort: 0),
    ]);
    expect(found.unusable, [(name: 'web: rule', issue: ImportIssue.tunnel)]);
  });

  test('a host with Telnet only is a Telnet host with its own sign-in', () async {
    final password = testSecret();
    final identity = termius.identity('admin', label: 'Switches', password: password, isVisible: true);
    final config = termius.add('telnet_configs', {'port': 2323, 'identity': ref(identity)});
    termius.host('switch', '10.0.0.1', more: {'telnet_config': ref(config)});
    await importAll(termius.found(), passwords: true);
    final host = saved('switch');
    expect((host.protocol, host.port, host.username), (ConnectionProtocol.telnet, 2323, 'admin'));
    expect(host.password == password, isTrue);
  });

  test('what did not come along is named with its host', () async {
    final telnet = termius.add('telnet_configs', {'port': 23});
    final config = termius.config(more: {'proxycommand': ref(1), 'identity': ref(77)});
    termius
      ..host('web', '10.0.0.1', config: config, more: {'telnet_config': ref(telnet)})
      ..add('host_chains', {
        'ssh_config': ref(config),
        'hosts_chain': [ref(99)],
      })
      ..host('nowhere', '');
    final found = termius.found();
    expect(found.hosts.single.jumps, isEmpty);
    expect(found.unusable.toSet(), {
      (name: 'nowhere', issue: ImportIssue.sessionKind),
      for (final issue in [ImportIssue.signInIncomplete, ImportIssue.telnetBesideSsh, ImportIssue.proxyKind])
        (name: 'web', issue: issue),
    });
  });

  test('records that this key does not open or that are damaged are counted, and the others come', () async {
    termius
      ..host('mine', '10.0.0.1')
      ..host('', '', more: {'label': termius.ofAnotherKey('team'), 'address': termius.ofAnotherKey('10.0.0.2')})
      ..rows['hosts']!.add((key: 3, fields: null));
    final found = termius.found();
    expect([for (final host in found.hosts) host.alias], ['mine']);
    expect(found.unusable, [(name: 'Termius (2)', issue: ImportIssue.termiusUnreadable)]);
  });

  test('hosts and keys of the same name stay apart', () async {
    final keys = [
      for (var i = 0; i < 2; i++) termius.key('key', await generateKey(KeyKind.ed25519, termius.sodium, 'k$i')),
    ];
    for (final (i, key) in keys.indexed) {
      termius.host(
        'web',
        '10.0.0.$i',
        config: termius.config(identity: termius.identity('me', key: key)),
      );
    }
    final result = await importAll(termius.found(), only: {'web (2)'});
    expect([...result.hosts, ...result.keys], ['web (2)', 'key (2)']);
    expect(saved('web (2)').host, '10.0.0.1');
  });

  test('importing again adds nothing', () async {
    final text = await generateKey(KeyKind.ed25519, termius.sodium, 'k');
    termius
      ..key('spare', text)
      ..identity('admin', label: 'Office', password: testSecret(), isVisible: true)
      ..add('snippets', {'label': termius.sealed('Top'), 'script': termius.sealed('htop')})
      ..host('web', '10.0.0.1', config: termius.config(identity: termius.identity('me')));
    final first = await importAll(termius.found(), passwords: true);
    expect(first.addedNothing, isFalse);
    expect([...first.keys, ...first.identities, ...first.snippets], ['spare', 'Office', 'Top']);
    for (final passwords in [true, false]) {
      final again = await importAll(termius.found(), passwords: passwords);
      expect(again.addedNothing, isTrue);
      expect(again.alreadySaved, ['web']);
    }
    expect(newSnippets(vault, termius.found()), isEmpty);
  });

  test('a host that arrived from another device while the list was open is not added twice', () async {
    termius.host('web', '10.0.0.1', config: termius.config(identity: termius.identity('me')));
    final found = termius.found();
    await vault.putAll([const HostEntry(id: 'synced', name: 'web', host: '10.0.0.1', username: 'me')]);
    final result = await importAll(found);
    expect(
      [result.hosts, result.alreadySaved],
      [
        isEmpty,
        ['web'],
      ],
    );
    expect(vault.hosts, hasLength(1));
  });
}
