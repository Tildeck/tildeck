import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';
import 'package:tildeck/teams/team_crypto.dart';
import 'package:tildeck/teams/team_event.dart';
import 'package:tildeck/vault/backup.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'test_secrets.dart';

const team = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=';
const vaultId = '0b7a1c52-6a0e-4a53-9f0e-3f6f6a0f5d01';
const dana = '1f0c2f56-7a55-4d0b-8f35-0a4f5d0c1a11', noam = '2a9e3b77-10c4-4e8e-9d21-5b7c8e6f2b22';

final password = testSecret();

HostEntry host(String id, {String name = 'Web', String? password}) =>
    HostEntry(id: id, name: name, host: '$id.example.com', username: 'deploy', password: password);

Map<String, Object?> dataOf(VaultEntry? entry) => entry!.dataJson();

void main() {
  late Directory dir;
  late VaultCrypto vaultCrypto;
  late TeamCrypto crypto;
  late PersonalVault danas, noams;
  final keys = <SecureKey>[];
  late DateTime now;

  Future<PersonalVault> person(String name) async {
    final vault = PersonalVault(
      crypto: Future.value(vaultCrypto),
      resolveFile: () async => File('${dir.path}/$name.json'),
    );
    await vault.load();
    await vault.create(password);
    return vault;
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('shared-vault');
    vaultCrypto = await VaultCrypto.load();
    crypto = TeamCrypto(vaultCrypto.sodium);
    now = DateTime.utc(2026, 12, 27, 12);
    (danas, noams) = (await person('dana'), await person('noam'));
    for (var generation = 1; generation <= 2; generation++) {
      keys.add(crypto.newSharedKey());
    }
  });

  tearDown(() async {
    danas.dispose();
    noams.dispose();
    for (final key in keys) {
      key.dispose();
    }
    keys.clear();
    await dir.delete(recursive: true);
  });

  String checkOf(int generation) => crypto.sharedKeyCheck(keys[generation - 1], team: team, vault: vaultId);
  Uint8List sealedTo(PersonalVault person, int generation) =>
      crypto.sealSharedKey(keys[generation - 1], person.memberKeys.public);

  Future<SharedVault> openFor(PersonalVault person, {TeamRole role = TeamRole.editor, String at = ''}) async {
    final vault = SharedVault.create(
      file: File('${dir.path}/shared$at-${identical(person, danas) ? 'dana' : 'noam'}.json'),
      personal: person,
      place: (team: team, vault: vaultId, generation: 1),
      account: identical(person, danas) ? dana : noam,
      sealedKey: sealedTo(person, 1),
      clock: () => now,
    );
    vault.role = role;
    expect(vault.open(check: checkOf(1)), isTrue);
    return vault;
  }

  Future<List<StoredRecord>> sent(SharedVault vault) async {
    final records = vault.dirtyRecords;
    await vault.applyPushed(accepted: vault.sending(records), conflicts: const []);
    return records;
  }

  Future<bool> takeNext(
    SharedVault vault,
    List<StoredRecord> records, {
    int generation = 2,
    bool afterRestore = false,
  }) => vault.takeGeneration(
    generation: generation,
    sealedKey: sealedTo(vault.personal, generation),
    check: checkOf(generation),
    records: records,
    cursor: 100,
    afterRestore: afterRestore,
  );

  test('the examples that the server also checks open and hold', () {
    final examples = jsonDecode(File('../server/tests/team_log_examples.json').readAsStringSync()) as Map;
    final people = {for (final person in examples['people'] as List) person['account'] as String: person as Map};
    PublicMemberKeys publicKeys(String account) =>
        (signing: people[account]!['signing_key'] as String, receiving: people[account]!['receiving_key'] as String);
    final label = Uint8List.fromList(utf8.encode(people[noam]!['vault_key_label'] as String));
    final sodium = vaultCrypto.sodium;
    final noamsVaultKey = SecureKey.fromList(sodium, sodium.crypto.genericHash(message: label, outLen: 32));
    final noamsKeys = crypto.memberKeys(noamsVaultKey);
    addTearDown(() {
      noamsKeys.dispose();
      noamsVaultKey.dispose();
    });
    final records = (examples['shared_records'] as List).cast<Map<String, dynamic>>();
    expect(records, isNotEmpty);
    for (final record in records) {
      final (team, vault) = (record['team_id'] as String, record['vault_id'] as String);
      final place = (team: team, vault: vault, generation: record['generation'] as int);
      final sealedKey = base64.decode(record['sealed_to_noam'] as String), check = record['check'] as String;
      final key = crypto.openSharedKey(noamsKeys, sealedKey, check: check, team: team, vault: vault)!;
      expect(crypto.openSharedKey(noamsKeys, sealedKey, check: check, team: team, vault: dana), isNull);
      final content = Sealed.fromJson(record);
      final (id, version) = (record['record_id'] as String, record['version'] as int);
      expect(utf8.decode(vaultCrypto.decryptSharedRecord(key, place, id, version, content)), record['text']);
      key.dispose();
      final author = record['author'] as String, signature = base64.decode(record['signature'] as String);
      final head = (id: id, version: version, deleted: record['deleted'] as bool, author: author);
      expect(crypto.recordSignatureHolds(publicKeys(author), place, head, content, signature), isTrue);
      for (final other in [
        (id: dana, version: version, deleted: head.deleted, author: author),
        (id: id, version: version + 1, deleted: head.deleted, author: author),
        (id: id, version: version, deleted: !head.deleted, author: author),
        (id: id, version: version, deleted: head.deleted, author: vault),
      ]) {
        expect(crypto.recordSignatureHolds(publicKeys(author), place, other, content, signature), isFalse);
      }
    }
  });

  test('what one member writes, the others read, and it names its author', () async {
    final danasCopy = await openFor(danas), noamsCopy = await openFor(noams, role: TeamRole.reader);
    await danasCopy.put(host('web', password: testSecret()));
    final records = await sent(danasCopy);
    expect(records.single.author, dana);
    expect(noamsCopy.holds(records.single, danas.memberKeys.public), isTrue);
    expect(noamsCopy.holds(records.single, noams.memberKeys.public), isFalse);
    await noamsCopy.applyPulled(records, 1);
    expect(dataOf(noamsCopy.entry<HostEntry>('web')), dataOf(danasCopy.entry<HostEntry>('web')));
    expect(noams.hosts, isEmpty);
  });

  test('a copy is kept across a restart and opens only with the key that the list names', () async {
    final vault = await openFor(danas);
    await vault.put(host('web'));
    await vault.flush();
    final again = await SharedVault.load(vault.file, danas);
    expect((again.status, again.hosts.length, again.place), (VaultStatus.locked, 0, vault.place));
    expect(again.open(check: checkOf(2)), isFalse);
    expect(again.open(check: checkOf(1)), isTrue);
    expect((again.hosts.single.id, again.waitingChanges), ('web', 1));
    again.lock();
    expect((again.status, again.hosts.length), (VaultStatus.locked, 0));
    await again.deleteFromDevice();
    expect(vault.file.existsSync(), isFalse);
  });

  test('a reader changes nothing', () async {
    final vault = await openFor(danas, role: TeamRole.reader);
    expect(() => vault.put(host('web')), throwsStateError);
    expect(() => vault.putAllOrNone([host('web')]), throwsStateError);
    expect((vault.hosts.length, vault.waitingChanges), (0, 0));
  });

  test('holds only what a shared vault can hold', () async {
    const deviceKey = KeyEntry(
      id: 'chip',
      name: 'This phone',
      deviceKey: DeviceKey(id: 'chip', device: 'Phone'),
      keyType: 'ecdsa-sha2-nistp256',
      fingerprint: 'SHA256:x',
      publicKey: 'ecdsa-sha2-nistp256 AAAA',
    );
    const relay = RelayEntry(id: 'relay', name: 'Office', agentId: 'agent');
    final vault = await openFor(danas);
    expect(() => vault.put(deviceKey), throwsArgumentError);
    expect(() => vault.put(relay), throwsArgumentError);

    final danger = StoredRecord(
      id: relay.id,
      version: 1,
      author: noam,
      sealed: vaultCrypto.encryptSharedRecord(
        keys.first,
        vault.place,
        relay.id,
        1,
        Uint8List.fromList(utf8.encode(jsonEncode({'v': 1, 'type': relay.type, 'data': relay.dataJson()}))),
      ),
    );
    await vault.applyPulled([danger], 1);
    expect((vault.relays.length, vault.damaged.length), (0, 0));
  });

  test('a change is later than what it replaces, also when the clock is behind', () async {
    final danasCopy = await openFor(danas), noamsCopy = await openFor(noams);
    await danasCopy.put(host('web'));
    final first = await sent(danasCopy);
    await noamsCopy.applyPulled(first, 1);
    now = now.subtract(const Duration(days: 1));
    await noamsCopy.put(host('web', name: 'Newer'));
    final second = await sent(noamsCopy);
    now = now.add(const Duration(hours: 1));
    await danasCopy.put(host('web', name: 'Also newer'));
    await danasCopy.applyPulled(second, 2);
    expect(danasCopy.hosts.single.name, anyOf('Newer', 'Also newer'));
    await danasCopy.put(host('web', name: 'Last'));
    await noamsCopy.applyPulled(await sent(danasCopy), 3);
    expect(noamsCopy.hosts.single.name, 'Last');
  });

  group('a new key', () {
    test('takes the changes that wait here along', () async {
      final danasCopy = await openFor(danas), noamsCopy = await openFor(noams);
      await danasCopy.putAll([host('web'), host('db')]);
      final first = await sent(danasCopy);
      await noamsCopy.applyPulled(first, 1);
      now = now.add(const Duration(minutes: 1));
      await noamsCopy.putAll([host('db', name: 'Edited here'), host('new')], deleting: ['web']);
      final draft = host('draft');
      noamsCopy.keepUnfinished(draft);

      expect(await takeNext(noamsCopy, danasCopy.resealed(first, keys.last)), isTrue);
      expect(noamsCopy.generation, 2);
      expect({for (final h in noamsCopy.hosts) h.id: h.name}, {'db': 'Edited here', 'new': 'Web'});
      expect(noamsCopy.kept, isEmpty);
      expect(dataOf(noamsCopy.unfinished<HostEntry>().single.draft), draft.dataJson());
      final waiting = {for (final r in noamsCopy.dirtyRecords) r.id: r};
      expect({for (final r in waiting.values) r.id: r.version}, {'web': 2, 'db': 2, 'new': 1});
      expect(waiting.values.every((r) => noamsCopy.holds(r, noams.memberKeys.public)), isTrue);

      await takeNext(danasCopy, danasCopy.resealed(first, keys.last));
      await danasCopy.applyPulled(await sent(noamsCopy), 101);
      expect({for (final h in danasCopy.hosts) h.id: h.name}, {'db': 'Edited here', 'new': 'Web'});
    });

    test('a key that the list does not name changes nothing', () async {
      final vault = await openFor(danas);
      await vault.put(host('web'));
      final taken = await vault.takeGeneration(
        generation: 2,
        sealedKey: sealedTo(danas, 1),
        check: checkOf(2),
        records: const [],
        cursor: 5,
      );
      expect((taken, vault.generation, vault.hosts.length), (false, 1, 1));
    });

    test('what is missing, older, or different in it stays here until the user drops or sends it', () async {
      final danasCopy = await openFor(danas);
      await danasCopy.putAll([host('gone'), host('older'), host('other'), host('same'), host('dead')]);
      final first = await sent(danasCopy);
      now = now.add(const Duration(minutes: 1));
      await danasCopy.putAll([host('older', name: 'Second')], deleting: ['dead']);
      await sent(danasCopy);
      List<StoredRecord> only(Iterable<StoredRecord> records, String id) => [
        for (final record in records)
          if (record.id == id) record,
      ];
      final foreign = await openFor(noams, at: '-foreign');
      await foreign.put(host('other', name: 'Changed by the server'));
      final next = danasCopy.resealed([
        ...only(first, 'older'),
        ...only(foreign.dirtyRecords, 'other'),
        ...only(first, 'same'),
      ], keys.last);

      await takeNext(danasCopy, next);
      expect({for (final kept in danasCopy.kept) kept.id: kept.author}, {'gone': dana, 'older': dana, 'other': dana});
      expect(
        {for (final h in danasCopy.hosts) h.id: h.name},
        {'gone': 'Web', 'older': 'Second', 'other': 'Web', 'same': 'Web'},
      );
      expect(danasCopy.dirtyRecords, isEmpty);

      await danasCopy.flush();
      final again = await SharedVault.load(danasCopy.file, danas, clock: () => now)
        ..role = TeamRole.editor
        ..open(check: checkOf(2));
      expect({for (final kept in again.kept) kept.id}, {'gone', 'older', 'other'});
      await again.applyPulled(only(next, 'older'), 101);
      expect(again.kept.length, 3);
      await again.dropKept(['other']);
      expect(again.entry<HostEntry>('other')!.name, 'Changed by the server');
      await again.sendKept(['gone', 'older']);
      expect({for (final r in again.dirtyRecords) r.id: r.version}, {'gone': 1, 'older': 2});
      expect(again.dirtyRecords.every((r) => again.holds(r, danas.memberKeys.public)), isTrue);
      expect(again.kept, isEmpty);
      final other = await openFor(noams);
      await takeNext(other, next);
      await other.applyPulled(await sent(again), 102);
      expect(
        {for (final h in other.hosts) h.id: h.name},
        {'gone': 'Web', 'older': 'Second', 'other': 'Changed by the server', 'same': 'Web'},
      );
    });

    test('drops and counts the changes of someone who may no longer edit', () async {
      final danasCopy = await openFor(danas), noamsCopy = await openFor(noams);
      await danasCopy.put(host('web'));
      final first = await sent(danasCopy);
      await noamsCopy.applyPulled(first, 1);
      await noamsCopy.putAll([host('web', name: 'Not sent'), host('new')]);
      noamsCopy.role = TeamRole.reader;
      await takeNext(noamsCopy, danasCopy.resealed(first, keys.last));
      expect((noamsCopy.hosts.single.name, noamsCopy.droppedChanges, noamsCopy.waitingChanges), ('Web', 2, 0));
    });

    test('a change that is being written meanwhile is written under the new key', () async {
      final vault = await openFor(danas);
      late Future<bool> taking;
      await vault.putAllOrNone(
        [host('web')],
        togetherWith: () async {
          taking = takeNext(vault, const []);
        },
      );
      expect(await taking, isTrue);
      expect(vault.hosts.single.id, 'web');
      expect(vault.holds(vault.dirtyRecords.single, danas.memberKeys.public), isTrue);
    });
  });

  test('a change is kept when the vault is locked while it is written', () async {
    final vault = await openFor(danas);
    final writing = vault.put(host('web'));
    vault.lock();
    await writing;
    final again = await SharedVault.load(vault.file, danas)
      ..role = TeamRole.editor;
    expect(again.open(check: checkOf(1)), isTrue);
    expect([for (final host in again.hosts) host.id], ['web']);
    expect(again.dirtyRecords.single.id, 'web');
  });

  test('a copy that was deleted still says which vault it was', () async {
    final vault = await openFor(danas);
    await vault.put(host('web'));
    var told = false;
    vault.addListener(() => told = told || vault.isDeletedFromDevice);
    await vault.deleteFromDevice();
    expect((vault.vaultId, vault.isDeletedFromDevice, told, vault.file.existsSync()), (vaultId, true, true, false));
  });

  test('after a restore every entry that differs stays until the user decides', () async {
    final danasCopy = await openFor(danas), noamsCopy = await openFor(noams);
    await danasCopy.putAll([host('newer here'), host('older here'), host('same')]);
    final backup = await sent(danasCopy);
    await noamsCopy.applyPulled(backup, 1);
    now = now.add(const Duration(minutes: 1));
    await danasCopy.putAll([host('newer here', name: 'Second'), host('since')]);
    await sent(danasCopy);
    now = now.add(const Duration(minutes: 1));
    await noamsCopy.putAll([host('older here', name: 'After the restore')]);
    final server = {for (final r in backup) r.id: r, for (final r in await sent(noamsCopy)) r.id: r};

    await takeNext(danasCopy, server.values.toList(), generation: 1, afterRestore: true);
    expect(
      {for (final kept in danasCopy.kept) kept.id: kept.newerHere},
      {'newer here': true, 'older here': false, 'since': true},
    );
    expect(danasCopy.dirtyRecords, isEmpty);
    await danasCopy.sendKept(['newer here', 'since']);
    await danasCopy.dropKept(['older here']);
    expect({for (final r in danasCopy.dirtyRecords) r.id: r.version}, {'newer here': 2, 'since': 1});
    expect(danasCopy.entry<HostEntry>('older here')!.name, 'After the restore');
  });

  test('what the personal vault keeps about teams stays with its account', () async {
    final keys = noams.memberKeys.public;
    await danas.putAll([
      host('own'),
      JoinedTeamEntry(id: 'joined', ownAccount: dana, team: team, addedBy: noam, addedByKeys: keys),
      TeamContactEntry(
        id: 'contact',
        ownAccount: dana,
        account: noam,
        address: 'noam@example.com',
        keys: keys,
        compared: true,
      ),
    ]);
    final brought = await readBackup(exportBackup(danas), password, vaultCrypto);
    expect({for (final entry in brought) entry.id}, {'own'});
    SyncAccount account(String email, {String server = 'https://sync.example.com'}) =>
        SyncAccount(server: server, email: email, deviceId: 'device', deviceName: 'Laptop', token: testSecret());
    await danas.setAccount(account('dana@example.com'));
    expect(danas.entry<JoinedTeamEntry>('joined'), isNull);
    await danas.put(JoinedTeamEntry(id: 'joined', ownAccount: dana, team: team, addedBy: noam, addedByKeys: keys));
    await danas.setAccount(null);
    await danas.setAccount(account('dana@example.com'));
    expect(danas.entry<JoinedTeamEntry>('joined')!.addedByKeys, keys);
    await danas.setAccount(account('other@example.com'));
    expect(danas.entry<JoinedTeamEntry>('joined')!.addedByKeys, keys);
    await danas.setAccount(account('dana@example.com', server: 'https://other.example.com'));
    expect((danas.entry<JoinedTeamEntry>('joined'), danas.hosts.single.id), (null, 'own'));
  });
}
