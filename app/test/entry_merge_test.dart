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
}
