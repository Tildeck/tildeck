import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/cloud/host_ids.dart';
import 'package:tildeck/vault/entry_merge.dart';
import 'package:tildeck/vault/models.dart';

import 'test_secrets.dart';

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
    final token = testSecret();
    List<VaultEntry> linked(String device, {required String name}) {
      final link = CloudLinkEntry(
        id: 'link-$device',
        provider: CloudProvider.hetzner,
        groupId: 'group-$device',
        hostIdSeed: 'seed-$device',
        credentials: {'token': token},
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
    final edited = merge.add.single as HostEntry;
    expect(edited.name, 'My database', reason: 'the user edited it');
    expect(edited.id, hostIdFor('seed-pc', 'db'), reason: 'so that the link knows it when it is deleted');
    expect((edited.cloud?.linkId, edited.cloud?.idSeed), ('link-pc', 'seed-pc'));
  });
  group('two vaults from one backup, whose entries share their ids', () {
    HostEntry web({String? jumpHostId}) => HostEntry(
      id: 'id-web',
      name: 'web',
      host: 'web.test',
      username: 'ops',
      auth: HostAuth.key,
      keyId: 'id-key',
      jumpHostId: jumpHostId,
    );
    const rule = PortForwardEntry(
      id: 'id-rule',
      name: 'Postgres',
      hostId: 'id-web',
      bindPort: 5432,
      destHost: 'db',
      destPort: 5432,
    );
    const other = HostEntry(id: 'id-other', name: 'other', host: 'other.test', username: 'ops');
    final material = <String, String>{};
    KeyEntry key(String name, {String id = 'id-key'}) =>
        KeyEntry(id: id, name: name, privateKey: material.putIfAbsent(name, testSecret));

    EntryMerge merged(List<VaultEntry> mine, List<VaultEntry> theirs) {
      var number = 0;
      return mergeEntries(
        mine: mine,
        theirs: theirs,
        taken: {for (final entry in theirs) entry.id},
        newId: () => 'new-${++number}',
      );
    }

    test('a key that differs brings the host that signs in with it, and what uses that host', () {
      final merge = merged([rule, web(), key('mine'), other], [rule, web(), key('theirs'), other]);
      expect(merge.already, 1);
      final host = merge.add.whereType<HostEntry>().single, brought = merge.add.whereType<KeyEntry>().single;
      expect(brought.name, 'mine');
      expect(host.keyId, brought.id);
      expect(merge.add.whereType<PortForwardEntry>().single.hostId, host.id);
      expect({'id-key', 'id-web', 'id-rule'}.intersection({for (final entry in merge.add) entry.id}), isEmpty);
    });

    for (final (order, arranged) in [
      ('before', (VaultEntry host, VaultEntry key) => [host, key]),
      ('after', (VaultEntry host, VaultEntry key) => [key, host]),
    ]) {
      test('a host listed $order its new key keeps it when the account has that key under another id', () {
        final mine = [rule, ...arranged(web(), key('new'))];
        final first = merged(mine, [web(), key('old'), key('new', id: 'id-by-hand'), rule]);
        final host = first.add.whereType<HostEntry>().single;
        expect(first.add.whereType<KeyEntry>(), isEmpty);
        expect(host.keyId, 'id-by-hand');
        expect(first.add.whereType<PortForwardEntry>().single.hostId, host.id);

        final afterAnotherDevice = [web(), key('old'), key('new', id: 'id-by-hand'), host];
        final second = merged(mine, afterAnotherDevice);
        expect(second.already, 2, reason: 'the first device brought the same host and key');
        expect((second.add.single as PortForwardEntry).hostId, host.id);
      });
    }

    test('a cloud group whose jump host is one of its own machines is the same one, or is brought whole', () {
      List<VaultEntry> cloud({String jumpUser = 'ops'}) => [
        const GroupEntry(id: 'id-group', name: 'Cloud', jumpHostId: 'id-jump'),
        HostEntry(
          id: 'id-jump',
          name: 'jump',
          group: 'Cloud',
          host: 'jump.test',
          username: jumpUser,
          cloud: const CloudOrigin(
            linkId: 'id-link',
            provider: CloudProvider.hetzner,
            machine: 'm',
            idSeed: 'seed',
            name: 'jump',
            address: 'jump.test',
          ),
        ),
        const CloudLinkEntry(
          id: 'id-link',
          provider: CloudProvider.hetzner,
          groupId: 'id-group',
          hostIdSeed: 'seed',
          credentials: {},
        ),
      ];
      expect(merged(cloud(), cloud()).add, isEmpty);
      for (final mine in [cloud(jumpUser: 'root'), cloud(jumpUser: 'root').reversed.toList()]) {
        final merge = merged(mine, cloud());
        final group = merge.add.whereType<GroupEntry>().single, jump = merge.add.whereType<HostEntry>().single;
        final link = merge.add.whereType<CloudLinkEntry>().single;
        expect((group.name, jump.group), ('Cloud (2)', 'Cloud (2)'));
        expect((group.jumpHostId, jump.cloud!.linkId, link.groupId), (jump.id, link.id, group.id));
      }
    });

    test('what a newer version saved without a value does not make another entry of it', () {
      HostEntry saved(Map<String, Object?> newer) =>
          VaultEntry.fromJson('id-web', HostEntry.recordType, {...web().dataJson(), ...newer}) as HostEntry;
      final unset = saved({'new_option': null, 'new_switch': false, 'new_list': <String>[], 'new_text': ''});
      expect(merged([unset], [web()]).add, isEmpty);
      expect(merged([web()], [unset]).add, isEmpty);
      expect(
        merged(
          [
            saved({'new_switch': true}),
          ],
          [unset],
        ).add,
        hasLength(1),
      );
    });

    test('nothing is added when nothing differs, however the entries refer to each other', () {
      final all = [
        rule,
        web(jumpHostId: 'id-other'),
        key('same'),
        other.copyWith(jumpHostIds: ['id-web']),
      ];
      expect(merged(all, all).already, 4);
    });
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
      final merge = merged([
        GroupEntry(id: 'mine', name: 'Production', username: 'deploy', password: testSecret()),
        const GroupEntry(id: 'mine-web', name: 'Production/Web', port: 2222),
        const HostEntry(id: 'host', name: 'web', group: 'Production/Web', host: 'web.test', username: ''),
        const HostEntry(id: 'other', name: 'db', group: 'Data', host: 'db.test', username: ''),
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

    test('is the same one when its details are the same, or when it has none and no hosts', () {
      final same = merged(const [
        GroupEntry(id: 'mine', name: ' Production', username: 'admin'),
        GroupEntry(id: 'mine-web', name: 'Production/Web'),
        HostEntry(id: 'host', name: 'db', group: 'Production', host: 'db.test', username: ''),
      ]);
      expect(same.already, 2);
      expect((same.add.single as HostEntry).group, 'Production');
    });

    for (final (what, own) in [
      ('its hosts alone make it', const <GroupEntry>[]),
      ('it has no details', const [GroupEntry(id: 'mine-web', name: 'Production/Web')]),
    ]) {
      test('is brought beside it when $what, so that its hosts take nothing from the account', () {
        final merge = merged([
          const GroupEntry(id: 'mine', name: 'Production', username: 'admin'),
          ...own,
          const HostEntry(id: 'host', name: 'db', group: 'Production/Web', host: 'db.test', username: ''),
        ]);
        expect(merge.already, 1);
        expect(merge.add.whereType<HostEntry>().single.group, 'Production/Web (2)');
        expect(
          [for (final e in merge.add.whereType<GroupEntry>()) e.name],
          [for (final _ in own) 'Production/Web (2)'],
        );
      });
    }

    GroupEntry fromANewerVersion(String id, Object? setting) =>
        VaultEntry.fromJson(id, GroupEntry.recordType, {'name': 'Production', 'wake_on_lan': setting}) as GroupEntry;
    const plain = GroupEntry(id: 'plain', name: 'Production');
    const host = HostEntry(id: 'host', name: 'db', group: 'Production', host: 'db.test', username: '');

    for (final (whose, mine, theirs) in [
      ('of this vault', fromANewerVersion('newer', true), plain),
      ('of the account', plain, fromANewerVersion('newer', true)),
    ]) {
      test('is brought beside it when only a newer version knows the details $whose', () {
        final merge = mergeEntries(mine: [mine, host], theirs: [theirs], taken: {theirs.id}, newId: () => 'new');
        expect(merge.add.whereType<GroupEntry>().single.name, 'Production (2)');
        expect(merge.add.whereType<GroupEntry>().single.newerFields, mine.newerFields);
        expect(merge.add.whereType<HostEntry>().single.group, 'Production (2)');
      });
    }

    test('is the same one when a newer version saved its details empty', () {
      final merge = mergeEntries(
        mine: [fromANewerVersion('newer', false), host],
        theirs: [plain],
        taken: {plain.id},
        newId: () => 'new',
      );
      expect((merge.add.single as HostEntry).group, 'Production');
    });

    test('is brought beside it when only the hosts of the account make the group', () {
      final merge = mergeEntries(
        mine: const [
          GroupEntry(id: 'mine', name: 'Production', port: 2222),
          HostEntry(id: 'host', name: 'db', group: 'Production', host: 'db.test', username: ''),
        ],
        theirs: const [
          HostEntry(id: 'their-host', name: 'web', group: 'Production/Web', host: 'web.test', username: ''),
        ],
        taken: {'their-host'},
        newId: () => 'new',
      );
      expect((merge.add.first as GroupEntry).name, 'Production (2)');
      expect((merge.add.last as HostEntry).group, 'Production (2)');
    });
  });
}
