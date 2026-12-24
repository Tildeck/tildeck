import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/vault/entry_merge.dart';
import 'package:tildeck/vault/models.dart';

void main() {
  test('a snippet that both vaults hold is not doubled when it last ran on other hosts', () {
    const mine = SnippetEntry(id: 'a', name: 'Uptime', command: 'uptime', targets: ['web']);
    const theirs = SnippetEntry(id: 'b', name: 'Uptime', command: 'uptime', targets: ['db']);
    const other = SnippetEntry(id: 'c', name: 'Uptime', command: 'uptime -p');
    final merge = mergeEntries(mine: [mine, other], theirs: [theirs], taken: {'b'}, newId: () => 'new');
    expect(merge.already, 1);
    expect([for (final entry in merge.add) entry.id], ['c']);
  });

  test('an account linked on both devices with the same choices is one link with one host for each machine', () {
    List<VaultEntry> linked(String device, {required String name}) {
      final link = CloudLinkEntry(
        id: 'link-$device',
        provider: CloudProvider.hetzner,
        groupId: 'group-$device',
        hostIdSeed: 'seed-$device',
        credentials: const {'token': 'same'},
      );
      HostEntry host(String machine, String name) => HostEntry(
        id: '$machine-$device',
        name: name,
        group: 'Cloud',
        host: '$machine.test',
        username: '',
        cloud: CloudOrigin(
          linkId: link.id,
          provider: link.provider,
          machine: machine,
          idSeed: link.hostIdSeed,
          name: machine,
          address: '$machine.test',
        ),
      );
      return [
        host('web', 'web'),
        host('db', name),
        CloudRefreshEntry(
          id: 'refresh-$device',
          linkId: link.id,
          at: DateTime(2026, 1, device.length),
          result: CloudResult(added: device.length),
        ),
        link,
        GroupEntry(id: link.groupId, name: 'Cloud'),
      ];
    }

    final merge = mergeEntries(
      mine: linked('phone', name: 'My database'),
      theirs: linked('pc', name: 'db'),
      taken: const {},
      newId: () => 'new',
    );
    expect(merge.add.map((entry) => entry.id), ['db-phone'], reason: 'the user edited it');
    expect((merge.add.single as HostEntry).cloud?.linkId, 'link-pc');
  });
  group('a group named like one of the account', () {
    const theirs = [
      GroupEntry(id: 'theirs', name: 'Production', username: 'admin'),
      GroupEntry(id: 'theirs-web', name: 'Production/Web', port: 2222),
      HostEntry(id: 'their-host', name: 'web', group: 'Production/Web', host: 'web.test', username: ''),
    ];

    EntryMerge merged(List<VaultEntry> mine) =>
        mergeEntries(mine: mine, theirs: theirs, taken: {for (final entry in theirs) entry.id}, newId: () => 'new');

    test('is brought beside it when its details differ, with its groups and hosts', () {
      final merge = merged(const [
        GroupEntry(id: 'mine', name: 'Production', username: 'deploy', password: 'p'),
        GroupEntry(id: 'mine-web', name: 'Production/Web', port: 2222),
        HostEntry(id: 'host', name: 'web', group: 'Production/Web', host: 'web.test', username: ''),
        HostEntry(id: 'other', name: 'db', group: 'Data', host: 'db.test', username: ''),
      ]);
      expect(merge.already, 0);
      expect(
        [
          for (final e in merge.add)
            if (e is GroupEntry) (e.name, e.username, e.port),
        ],
        [('Production (2)', 'deploy', null), ('Production (2)/Web', null, 2222)],
      );
      expect(
        [
          for (final e in merge.add)
            if (e is HostEntry) e.group,
        ],
        ['Production (2)/Web', 'Data'],
      );
    });

    test('is the same one when its details are the same, or when it has none', () {
      final same = merged(const [
        GroupEntry(id: 'mine', name: ' Production', username: 'admin'),
        GroupEntry(id: 'mine-web', name: 'Production/Web'),
        HostEntry(id: 'host', name: 'db', group: 'Production/Web', host: 'db.test', username: ''),
      ]);
      expect(same.already, 2);
      expect((same.add.single as HostEntry).group, 'Production/Web');
    });
  });
}
