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

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('tildeck-restoration');
    vault = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
    await vault.load();
    await vault.create(testSecret());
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
    expect(offered(compare([...backup, host('h')])), {'db': true, 'h': true});
    await restore(compare([...backup, host('h')]), {'db'});
    expect(vault.entry<HostEntry>('h'), isNotNull);
  });

  test('a damaged entry is counted and the others are read', () async {
    await vault.putAll([host('a'), host('b'), host('c')]);
    final file = jsonDecode(utf8.decode(bytes())) as Map<String, dynamic>;
    final records = file['records'] as List;
    (records[0] as Map)['ct'] = 'not base64!';
    (records[1] as Map)['ct'] = base64.encode(List.filled(64, 1));
    final read = readOwnBackup(vault, utf8.encode(jsonEncode(file)));
    expect((read.entries.length, read.unreadable), (1, 2));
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
