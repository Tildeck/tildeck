import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/database/database_kind.dart';
import 'package:tildeck/ssh/host_os.dart';
import 'package:tildeck/vault/backup.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/restoration.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'test_secrets.dart';

HostEntry host(
  String id, {
  String name = 'Web',
  String group = '',
  String? keyId,
  CloudOrigin? cloud,
  HostOs? os,
  List<String> jumps = const [],
}) => HostEntry(
  id: id,
  name: name,
  group: group,
  host: '$id.example.test',
  username: 'ops',
  auth: keyId == null ? HostAuth.password : HostAuth.key,
  keyId: keyId,
  cloud: cloud,
  os: os,
  jumpHostId: jumps.lastOrNull,
);

void main() {
  late Directory dir;
  late PersonalVault vault;
  late String password;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('tildeck-restoration');
    vault = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
    await vault.load();
    password = testSecret();
    await vault.create(password);
  });
  tearDown(() => dir.delete(recursive: true));

  Uint8List bytes() => utf8.encode(exportBackup(vault));

  Restoration compare(List<VaultEntry> backup) => Restoration(vault, backup);

  Map<String, bool> offered(Restoration restoration) => {for (final item in restoration.items) item.id: item.isDeleted};

  Future<int> restore(Restoration restoration, Set<String> ids) =>
      restoration.restore(restoration.items.where((item) => ids.contains(item.id)));

  test('what was deleted or changed since is offered, and what was added since is not touched', () async {
    await vault.putAll([host('same'), host('changed'), host('deleted')]);
    final backup = readOwnBackup(vault, bytes()).entries;
    await vault.put(host('changed', name: 'Renamed'));
    await vault.put(host('added'));
    await vault.delete('deleted');

    final restoration = compare(backup);
    expect(offered(restoration), {'changed': false, 'deleted': true});
    expect(await restore(restoration, {'changed', 'deleted'}), 2);
    expect(vault.entry<HostEntry>('changed')!.name, 'Web');
    expect({for (final entry in vault.hosts) entry.id}, {'same', 'changed', 'deleted', 'added'});
    expect(compare(backup).items, isEmpty);
  });

  test('a system that was recognized since does not make a host look changed', () async {
    await vault.put(host('h'));
    final backup = readOwnBackup(vault, bytes()).entries;
    await vault.put(host('h', os: HostOs.values.first));
    expect(compare(backup).items, isEmpty);
  });

  test('an entry comes back with everything deleted that it needs, and nothing that is still here', () async {
    await vault.putAll([
      const GroupEntry(id: 'g', name: 'Work', username: 'ops'),
      const GroupEntry(id: 'inner', name: 'Work/Web'),
      KeyEntry(id: 'k', name: 'Ops key', privateKey: testSecret()),
      host('jump'),
      host('h', group: 'Work/Web', keyId: 'k', jumps: ['jump']),
      const WorkspaceEntry(id: 'w', name: 'Morning', hostIds: ['h', 'local:bash']),
      const SnippetFolderEntry(id: 'f', name: 'Daily'),
      const SnippetEntry(id: 's', name: 'Update', command: 'apt update', folder: 'Daily'),
    ]);
    final backup = readOwnBackup(vault, bytes()).entries;
    await vault.putAll([host('jump', name: 'Kept')], deleting: ['g', 'inner', 'k', 'h', 'w', 'f', 's']);

    final restoration = compare(backup);
    expect(await restore(restoration, {'w', 's'}), 7);
    for (final id in ['g', 'inner', 'k', 'h', 'w', 'f', 's']) {
      expect(vault.entry<VaultEntry>(id), isNotNull, reason: id);
    }
    expect(vault.entry<HostEntry>('jump')!.name, 'Kept');
  });

  test('a group made again under its name is changed in place, and its cloud account points to it', () async {
    await vault.putAll([
      const GroupEntry(id: 'old', name: 'Cloud', username: 'ops'),
      const CloudLinkEntry(id: 'link', provider: CloudProvider.hetzner, groupId: 'old', hostIdSeed: 'seed'),
    ]);
    final backup = readOwnBackup(vault, bytes()).entries;
    await vault.putAll(
      [const GroupEntry(id: 'new', name: 'Cloud', username: 'root')],
      deleting: ['old', 'link'],
    );

    final restoration = compare(backup);
    expect(offered(restoration), {'old': false, 'link': true});
    await restore(restoration, {'link'});
    expect(vault.entry<CloudLinkEntry>('link')!.groupId, 'new');
    expect(vault.groups.single.username, 'root', reason: 'the group was not chosen');
    await restore(compare(backup), {'old'});
    expect((vault.groups.single.id, vault.groups.single.username), ('new', 'ops'));
  });

  test('a group that has another name now stays, and the old one comes back beside it', () async {
    await vault.putAll([
      const GroupEntry(id: 'g', name: 'Work', username: 'ops'),
      const CloudLinkEntry(id: 'link', provider: CloudProvider.hetzner, groupId: 'g', hostIdSeed: 'seed'),
      host('h', group: 'Work'),
    ]);
    final backup = readOwnBackup(vault, bytes()).entries;
    await vault.putAll([const GroupEntry(id: 'g', name: 'Office', username: 'ops'), host('h', group: 'Office')]);
    final renamed = compare(backup);
    expect(offered(renamed), {'g': true, 'h': false});
    await restore(renamed, {'h'});
    expect({for (final group in vault.groups) group.name}, {'Office', 'Work'});
    expect(vault.entry<HostEntry>('h')!.group, 'Work');

    await vault.putAll([
      const GroupEntry(id: 'g', name: 'Office'),
      GroupEntry(id: vault.groupNamed('Work')!.id, name: 'Work', username: 'root'),
    ]);
    await restore(compare(backup), {'g'});
    expect({for (final group in vault.groups) group.name: group.username}, {'Office': null, 'Work': 'ops'});
  });

  test('something made again with the same content is used and not doubled', () async {
    await vault.putAll([
      const IdentityEntry(id: 'old', name: 'Ops', username: 'ops'),
      const HostEntry(id: 'h', name: 'Web', host: 'h.example.test', username: '', identityId: 'old'),
    ]);
    final backup = readOwnBackup(vault, bytes()).entries;
    await vault.putAll(
      [const IdentityEntry(id: 'new', name: 'Ops', username: 'ops')],
      deleting: ['old', 'h'],
    );
    expect(offered(compare(backup)), {'h': true});
    expect(await restore(compare(backup), {'h'}), 1);
    expect(vault.identities.single.id, 'new');
    expect(vault.entry<HostEntry>('h')!.identityId, 'new');
  });

  test('an entry edited to look like a deleted one does not stand in for it', () async {
    IdentityEntry identity(String id, String username) => IdentityEntry(id: id, name: 'Ops', username: username);
    await vault.putAll([identity('a', 'ops'), identity('b', 'root')]);
    final backup = readOwnBackup(vault, bytes()).entries;
    await vault.putAll([identity('b', 'ops')], deleting: ['a']);
    final restoration = compare(backup);
    expect(offered(restoration), {'a': true, 'b': false});
    await restore(restoration, {'a', 'b'});
    expect({for (final entry in vault.identities) entry.id: entry.username}, {'a': 'ops', 'b': 'root'});
  });

  test('the hosts that a snippet runs on are compared too', () async {
    const snippet = SnippetEntry(id: 's', name: 'Update', command: 'apt update', targets: ['h']);
    await vault.putAll([host('h'), snippet]);
    final backup = readOwnBackup(vault, bytes()).entries;
    await vault.putAll([snippet.copyWith(targets: [])], deleting: ['h']);
    expect(offered(compare(backup)), {'s': false, 'h': true});
    expect(await restore(compare(backup), {'s'}), 2);
    expect(vault.snippets.single.targets, ['h']);
    expect(vault.hosts.single.id, 'h');
  });

  test('a snippet made since for other hosts is not taken for the deleted one', () async {
    SnippetEntry snippet(String id, String target) =>
        SnippetEntry(id: id, name: 'Update', command: 'apt update', targets: [target]);
    await vault.putAll([host('h'), host('other'), snippet('old', 'h')]);
    final backup = readOwnBackup(vault, bytes()).entries;
    await vault.putAll([snippet('new', 'other')], deleting: ['old']);
    expect(offered(compare(backup)), {'old': true});
    await restore(compare(backup), {'old'});
    expect({for (final entry in vault.snippets) entry.id: entry.targets.single}, {'old': 'h', 'new': 'other'});
  });

  test('an entry that cannot be read here comes back only when it is chosen, and a newer one never', () async {
    final secret = testSecret();
    await vault.putAll([
      KeyEntry(id: 'k', name: 'Ops key', privateKey: secret),
      host('h', keyId: 'k'),
      const ProxyEntry(id: 'p', name: 'Office', host: 'p.example.test', port: 1080),
    ]);
    final backup = readOwnBackup(vault, bytes()).entries;
    await vault.putAll(
      [
        const UnknownEntry(id: 'p', type: 'proxy', data: {'new': 1}, schema: 99),
      ],
      deleting: ['h'],
    );
    final file = File('${dir.path}/vault.json'), stored = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    final records = (stored['records'] as List).cast<Map<String, dynamic>>();
    records.singleWhere((record) => record['id'] == 'k')['ct'] = base64.encode(List.filled(64, 1));
    vault.lock();
    file.writeAsStringSync(jsonEncode(stored));
    await vault.load();
    await vault.unlock(password);
    expect(vault.damaged, ['k']);

    final restoration = compare(backup);
    expect(offered(restoration), {'k': false, 'h': true});
    expect(restoration.withNeeded(restoration.items.where((item) => item.id == 'h')), {'h'});
    await restore(restoration, {'k'});
    expect(vault.entry<KeyEntry>('k')!.privateKey == secret, isTrue, reason: 'the key');
  });

  test('a cloud machine whose cloud account is not in the vault comes back as an ordinary host', () async {
    const origin = CloudOrigin(
      linkId: 'link',
      provider: CloudProvider.hetzner,
      machine: '1',
      name: 'web',
      address: 'h.example.test',
    );
    await vault.putAll([
      const GroupEntry(id: 'g', name: 'Cloud'),
      const CloudLinkEntry(id: 'link', provider: CloudProvider.hetzner, groupId: 'g', hostIdSeed: 'seed'),
      host('h', group: 'Cloud', cloud: origin),
    ]);
    final backup = readOwnBackup(vault, bytes()).entries;
    await vault.putAll(const [], deleting: ['link', 'h']);
    await restore(compare(backup), {'h'});
    expect(vault.entry<HostEntry>('h')!.cloud, isNull);
    await vault.delete('h');
    await restore(compare(backup), {'h', 'link'});
    expect(vault.entry<HostEntry>('h')!.cloud?.linkId, 'link');
  });

  test('a database without its server, a relay agent, and history are not offered', () async {
    const database = DatabaseEntry(
      id: 'db',
      hostId: 'h',
      kind: DatabaseKind.postgres,
      port: 5432,
      username: 'ops',
      password: null,
      database: 'shop',
    );
    const backup = [
      RelayEntry(id: 'r', name: 'Office', agentId: 'a'),
      FoldedGroupsEntry(['Work']),
      UnknownEntry(id: 'u', type: 'newer', data: {}),
      database,
    ];
    expect(compare(backup).items, isEmpty);
    expect(
      compare(const [
        PortForwardEntry(id: 'f', name: 'Shop', hostId: 'h', bindPort: 8080),
        CloudLinkEntry(id: 'link', provider: CloudProvider.hetzner, groupId: 'g', hostIdSeed: 'seed'),
        UnknownEntry(id: 'h', type: 'host', data: {}),
      ]).items,
      isEmpty,
    );
    expect(offered(compare([...backup, host('h')])), {'db': true, 'h': true});
    await vault.put(const UnknownEntry(id: 'h', type: 'host', data: {}));
    expect(compare([...backup, host('h')]).items, isEmpty);
    await vault.delete('h');
    await restore(compare([...backup, host('h')]), {'db'});
    expect(vault.entry<HostEntry>('h'), isNotNull);
  });

  test('a damaged entry is counted and the others are read', () async {
    await vault.putAll([host('a'), host('b'), host('c')]);
    final file = jsonDecode(utf8.decode(bytes())) as Map<String, dynamic>;
    final records = file['records'] as List;
    (records[0] as Map)['ct'] = 'not base64!';
    (records[1] as Map)['ct'] = base64.encode(List.filled(64, 1));
    records.add({
      ...records[2] as Map,
      'id': 'short',
      'nonce': base64.encode([1]),
    });
    records.addAll([null, 7]);
    final read = readOwnBackup(vault, utf8.encode(jsonEncode(file)));
    expect((read.entries.length, read.unreadable), (1, 5));
  });

  test('a file of another vault or cut in the middle is refused', () async {
    final whole = bytes();
    final other = utf8.encode(utf8.decode(whole).replaceFirst(vault.vaultId, 'another'));
    for (final content in [other, whole.sublist(0, whole.length ~/ 2)]) {
      expect(
        () => readOwnBackup(vault, content),
        throwsA(isA<BackupException>().having((e) => e.problem, 'problem', BackupProblem.notABackup)),
      );
    }
  });
}
