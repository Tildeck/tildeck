import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/vault/groups.dart';
import 'package:tildeck/vault/host_settings.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/tags.dart';
import 'package:tildeck/vault/take_back.dart';
import 'package:tildeck/vault/vault.dart';

import 'hosts_support.dart';
import 'test_secrets.dart';

void main() {
  List<VaultEntry> tree() => [
    sampleHost('web', group: 'Prod / Web', tags: ['nginx', 'eu']),
    sampleHost('db', group: 'Prod', tags: ['eu']),
    sampleHost('home', tags: ['NAS']),
    const GroupEntry(id: 'g1', name: 'Prod', username: 'ops'),
    const GroupEntry(id: 'g2', name: 'Prod/Web', username: 'web'),
  ];

  Map<String, String> places(PersonalVault vault) => {
    for (final h in vault.hosts) h.id: h.group,
    for (final g in vault.groups) g.id: g.name,
  };

  test('renaming a group takes its hosts, subgroups and settings along', () async {
    final vault = await newVault(tree());
    await moveGroup(vault, 'Prod', 'Customers/Live');
    expect(places(vault), {
      'web': 'Customers/Live/Web',
      'db': 'Customers/Live',
      'home': '',
      'g1': 'Customers/Live',
      'g2': 'Customers/Live/Web',
    });
    expect(vault.groupNamed('Customers/Live/Web')?.username, 'web');
  });

  test('deleting a group moves its hosts up, or deletes them, and both can be undone', () async {
    final vault = await newVault(tree());
    final before = places(vault);
    final kept = await deleteGroupKeepingHosts(vault, 'Prod');
    expect(places(vault), {'web': 'Web', 'db': '', 'home': '', 'g2': 'Web'});
    await kept();
    expect(places(vault), before);
    final deleted = await deleteGroupWithHosts(vault, 'Prod');
    expect(places(vault), {'home': ''});
    await deleted();
    expect(places(vault), before);
  });

  test('taking back the deletion of a tag or a group keeps what was changed elsewhere meanwhile', () async {
    final vault = await newVault(tree());
    Future<void> elsewhere(String id, Map<String, Object?> change) =>
        vault.put(vault.entry<VaultEntry>(id)!.changedBy(change));

    final tagged = vault.entry<HostEntry>('web')!.tags;
    var takeBack = await deleteTag(vault, 'eu');
    await elsewhere('web', {'notes': 'rack 4', 'host': 'new.example.com'});
    await takeBack();
    final web = vault.entry<HostEntry>('web')!;
    expect(web.tags, tagged);
    expect((web.notes, web.host), ('rack 4', 'new.example.com'));

    takeBack = await deleteGroupKeepingHosts(vault, 'Prod');
    await elsewhere('web', {'port': 2200});
    await elsewhere('db', {'group': 'Home'});
    await takeBack();
    expect((vault.entry<HostEntry>('web')!.group, vault.entry<HostEntry>('web')!.port), ('Prod / Web', 2200));
    expect(vault.entry<HostEntry>('db')!.group, 'Home', reason: 'moved elsewhere since');

    takeBack = await deleteTag(vault, 'eu');
    await vault.delete('web');
    await takeBack();
    expect(vault.entry<HostEntry>('web'), isNull, reason: 'deleted elsewhere since');

    final db = vault.entry<HostEntry>('db')!;
    takeBack = await changeForNow(vault, deleting: [db]);
    await vault.put(db.changedBy({'notes': 'back already'}));
    await takeBack();
    expect(vault.entry<HostEntry>('db')!.notes, 'back already');
  });

  test('what is changed or deleted while a change is written is kept', () async {
    final vault = await newVault(tree());
    HostEntry? host(String id) => vault.entry<HostEntry>(id);
    final moving = changeForNow(
      vault,
      entries: [
        for (final id in ['web', 'db']) host(id)!.copyWith(group: 'Live'),
      ],
      deleting: [host('home')!],
    );
    expect(host('web')!.group, isNot('Live'), reason: 'nothing shows before it is saved');
    vault
      ..put(host('web')!.changedBy({'notes': 'rack 4'})).ignore()
      ..delete('db').ignore()
      ..put(host('home')!.changedBy({'notes': 'old'})).ignore();
    await moving;
    expect((host('web')!.group, host('web')!.notes), ('Live', 'rack 4'));
    expect((host('db'), host('home')), (null, null));

    await vault.flush();
    final stored = jsonDecode(await (await vault.resolveFile()).readAsString()) as Map<String, dynamic>;
    expect(
      {for (final r in stored['records'] as List) (r as Map)['id']: r['ct']},
      {for (final record in vault.storedRecords) record.id: record.sealed!.toJson()['ct']},
    );
  });

  test('a subgroup whose name exists outside the deleted group keeps its settings and links under a number', () async {
    final link = CloudLinkEntry(
      id: 'link',
      provider: CloudProvider.hetzner,
      groupId: 'inner-cloud',
      hostIdSeed: 'seed',
      credentials: {'token': testSecret()},
    );
    final vault = await newVault([
      const GroupEntry(id: 'prod', name: 'Prod'),
      const GroupEntry(id: 'inner', name: 'Prod/Web', port: 2222),
      const GroupEntry(id: 'inner-cloud', name: 'Prod/Cloud'),
      const GroupEntry(id: 'inner-plain', name: 'Prod/Plain'),
      const GroupEntry(id: 'inner-prod', name: 'Prod/Prod', username: 'ops'),
      const GroupEntry(id: 'inner-lab', name: 'Prod/Lab', username: 'lab'),
      const GroupEntry(id: 'outer', name: 'Web', port: 22),
      const GroupEntry(id: 'outer-cloud', name: 'Cloud'),
      const GroupEntry(id: 'outer-plain', name: 'Plain'),
      link,
      sampleHost('in-web', group: 'Prod/Web/EU'),
      sampleHost('in-plain', group: 'Prod/Plain'),
      sampleHost('out-web', group: 'Web'),
      sampleHost('out-lab', group: 'Lab'),
    ]);
    final before = places(vault);
    final takeBack = await deleteGroupKeepingHosts(vault, 'Prod');
    expect(places(vault), {
      'inner': 'Web (2)',
      'inner-cloud': 'Cloud (2)',
      'inner-prod': 'Prod',
      'inner-lab': 'Lab (2)',
      'outer': 'Web',
      'outer-cloud': 'Cloud',
      'outer-plain': 'Plain',
      'in-web': 'Web (2)/EU',
      'in-plain': 'Plain',
      'out-web': 'Web',
      'out-lab': 'Lab',
    });
    expect(vault.groupNamed('Web (2)')?.port, 2222);
    expect(vault.cloudLinks.single.groupId, 'inner-cloud');
    await takeBack();
    expect(places(vault), before);
  });

  test('a host raised out of a deleted group takes nothing from a group that was already there', () async {
    const host = HostEntry(id: 'web', name: 'web', group: 'Live/Prod/Web', host: 'web.test', username: '');
    final vault = await newVault([
      const GroupEntry(id: 'live', name: 'Live', username: 'live'),
      const GroupEntry(id: 'prod', name: 'Live/Prod'),
      const GroupEntry(id: 'outer', name: 'Live/Web', port: 2222, username: 'admin'),
      const GroupEntry(id: 'outer-deep', name: 'Live/App/EU', port: 2222),
      const GroupEntry(id: 'inner-api', name: 'Live/Prod/Api'),
      const GroupEntry(id: 'outer-api', name: 'Live/Api', port: 2222),
      const GroupEntry(id: 'inner-empty', name: 'Live/Prod/Empty'),
      const GroupEntry(id: 'outer-empty', name: 'Live/Empty', port: 2222),
      host,
      host.copyWith(id: 'direct', group: 'Live/Prod'),
      host.copyWith(id: 'deep', group: 'Live/Prod/App/EU'),
      host.copyWith(id: 'near', group: 'Live/Prod/App/US'),
      host.copyWith(id: 'api', group: 'Live/Prod/Api'),
    ]);
    final before = places(vault);
    Map<String, (String, int)> signIns() => {
      for (final h in vault.hosts) h.id: (SignIn.of(vault, h).username, portOf(vault, h)),
    };
    final signedInAs = signIns();
    expect(signedInAs.values.toSet(), {('live', 22)});
    final takeBack = await deleteGroupKeepingHosts(vault, 'Live/Prod');
    expect(signIns(), signedInAs);
    expect(places(vault), {
      'live': 'Live',
      'outer': 'Live/Web',
      'outer-deep': 'Live/App/EU',
      'outer-api': 'Live/Api',
      'outer-empty': 'Live/Empty',
      'inner-api': 'Live/Api (2)',
      'web': 'Live/Web (2)',
      'direct': 'Live',
      'deep': 'Live/App/EU (2)',
      'near': 'Live/App/US',
      'api': 'Live/Api (2)',
    });
    await takeBack();
    expect(places(vault), before);
  });

  test('details that only a newer version knows also keep a raised group apart', () async {
    VaultEntry newer(String id, String name) =>
        VaultEntry.fromJson(id, GroupEntry.recordType, {'name': name, 'wake_on_lan': true});
    final vault = await newVault([
      newer('inner', 'Prod/Web'),
      const GroupEntry(id: 'outer', name: 'Web'),
      newer('outer-db', 'Db'),
      sampleHost('db', group: 'Prod/Db'),
    ]);
    await deleteGroupKeepingHosts(vault, 'Prod');
    expect(places(vault), {'inner': 'Web (2)', 'outer': 'Web', 'outer-db': 'Db', 'db': 'Db (2)'});
    expect(vault.entry<GroupEntry>('inner')!.newerFields, {'wake_on_lan': true});
  });

  testWidgets('a group is created empty, renamed, moved and deleted from its menu', (tester) async {
    final vault = await tester.vaultWith(tree());
    await tester.showHosts(vault);
    await tester.tapKey('newGroup');
    await tester.type('newName', 'prod');
    await tester.tapKey('confirmName');
    expect(find.byType(AlertDialog), findsOneWidget, reason: 'the name is taken');
    await tester.type('newName', 'Customers');
    await tester.tapKey('confirmName');
    expect(byKey('group-Customers'), findsOneWidget, reason: 'shown without any hosts');

    await tester.tapKey('groupMenu-Prod/Web');
    await tester.tapKey('groupRename');
    await tester.type('newName', 'Sites');
    await tester.tapKey('confirmName');
    expect(vault.entry<HostEntry>('web')!.group, 'Prod/Sites');

    await tester.tapKey('groupMenu-Prod');
    await tester.tapKey('groupMove');
    expect(byKey('pickGroup-Prod/Sites'), findsNothing, reason: 'a group cannot move into itself');
    await tester.tapKey('pickGroup-Customers');
    expect(vault.entry<HostEntry>('web')!.group, 'Customers/Prod/Sites');
    expect(vault.entry<HostEntry>('db')!.group, 'Customers/Prod');

    await tester.tapKey('groupMenu-Customers/Prod');
    await tester.tapKey('groupDelete');
    await tester.tapKey('keepGroupHosts');
    expect(vault.entry<HostEntry>('web')!.group, 'Customers/Sites');
    await tester.tap(find.text('Undo'));
    await tester.saved();
    expect(vault.entry<HostEntry>('web')!.group, 'Customers/Prod/Sites');
    await tester.tapKey('groupMenu-Customers');
    await tester.tapKey('groupDelete');
    await tester.tapKey('deleteGroupHosts');
    expect(vault.hosts.map((h) => h.id), ['home']);
  });

  testWidgets('a group is chosen from suggestions while typing, and tags too', (tester) async {
    final vault = await tester.vaultWith(tree());
    await tester.showHosts(vault);
    await tester.tapKey('hostMenu-home');
    await tester.tapKey('hostEdit');
    await tester.ensureVisible(byKey('hostGroup'));
    await tester.type('hostGroup', 'web');
    await tester.tapKey('suggestion-Prod/Web');
    await tester.ensureVisible(byKey('hostTags'));
    await tester.type('hostTags', 'ng');
    await tester.tapKey('suggestion-nginx');
    await tester.tapKey('saveHost');
    final home = vault.entry<HostEntry>('home')!;
    expect((home.group, home.tags.join(',')), ('Prod/Web', 'NAS,nginx'));
  });

  testWidgets('clicking tags shows only the hosts that have all of them', (tester) async {
    final vault = await tester.vaultWith(tree());
    final opened = await tester.showHosts(vault);
    await tester.tapKey('tag-eu');
    expect(byKey('host-home'), findsNothing);
    expect(byKey('host-db'), findsOneWidget);
    await tester.tapKey('tag-nginx');
    expect(byKey('host-db'), findsNothing);
    expect(byKey('host-web'), findsOneWidget);
    await tester.tapKey('clearTags');
    expect(byKey('host-home'), findsOneWidget);
    expect(opened, isEmpty, reason: 'a tag filters, the rest of the card connects');
  });

  testWidgets('a tag is renamed and deleted on every host', (tester) async {
    final vault = await tester.vaultWith(tree());
    await tester.showHosts(vault);
    await tester.tapKey('filterTags');
    await tester.tapKey('tagMenu-eu');
    await tester.tapKey('renameTag');
    await tester.type('newName', 'europe');
    await tester.tapKey('confirmName');
    expect(tagCounts(vault), {'europe': 2, 'NAS': 1, 'nginx': 1});
    await tester.tapKey('tagMenu-europe');
    await tester.tapKey('deleteTag');
    expect(tagCounts(vault), {'NAS': 1, 'nginx': 1});
  });
}
