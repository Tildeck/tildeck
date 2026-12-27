import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart' show SecureKey;
import 'package:tildeck/vault/backup.dart';
import 'package:tildeck/vault/groups.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'test_secrets.dart';

void main() {
  final password = testSecret(), otherPassword = testSecret();
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('tildeck-newer'));
  tearDown(() => dir.delete(recursive: true));

  Future<PersonalVault> vaultNamed(String name, String secret) async {
    final vault = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/$name.json'));
    await vault.load();
    await vault.create(secret);
    return vault;
  }

  Future<SecureKey> keyOf(PersonalVault vault, String secret) async {
    final keys = await vault.crypto.deriveKeys(secret, vault.kdf);
    try {
      return vault.crypto.unwrapVaultKey(keys.keyEncryptionKey, vault.wrapPw, vault.vaultId);
    } finally {
      keys.dispose();
    }
  }

  Future<List<Map<String, dynamic>>> storedIn(PersonalVault vault, String secret) async {
    final key = await keyOf(vault, secret);
    try {
      return [
        for (final record in vault.storedRecords)
          if (!record.deleted)
            (jsonDecode(
                      utf8.decode(
                        vault.crypto.decryptRecord(key, vault.vaultId, record.id, record.version, record.sealed!),
                      ),
                    )
                    as Map<String, dynamic>)['data']
                as Map<String, dynamic>,
      ];
    } finally {
      key.dispose();
    }
  }

  Matcher asWrittenByTheNewerVersion(String name, String group) => allOf(
    containsPair('name', name),
    containsPair('group', group),
    containsPair('wake_on_lan', {'through': 'gateway'}),
  );

  HostEntry host(String id, {String group = ''}) =>
      HostEntry(id: 'id-$id', name: id, group: group, host: '$id.test', username: 'ops');

  Future<PersonalVault> vaultFromANewerVersion(String name) async {
    final vault = await vaultNamed(name, password);
    await vault.putAll([
      UnknownEntry(
        id: 'id-web',
        type: HostEntry.recordType,
        data: {
          ...host('web', group: 'Prod').dataJson(),
          'wake_on_lan': {'through': 'gateway'},
        },
      ),
      const GroupEntry(id: 'id-prod', name: 'Prod', port: 2222),
    ]);
    vault.lock();
    expect(await vault.unlock(password), isTrue);
    expect(vault.hosts.single.name, 'web', reason: 'this version knows the rest of it');
    return vault;
  }

  test('a restored backup keeps what a newer version wrote, in a new vault and in one that is here', () async {
    final text = exportBackup(await vaultFromANewerVersion('a'));
    final entries = await readBackup(text, password, await VaultCrypto.load());

    final here = await vaultNamed('b', otherPassword);
    await importBackup(here, entries);
    expect(await storedIn(here, otherPassword), contains(asWrittenByTheNewerVersion('web', 'Prod')));

    final fresh = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/c.json'));
    await fresh.load();
    await fresh.create(otherPassword, entries: entries);
    expect(await storedIn(fresh, otherPassword), contains(asWrittenByTheNewerVersion('web', 'Prod')));
  });

  test('joining another vault keeps what a newer version wrote, also under a new id and in a renamed group', () async {
    final mine = await vaultFromANewerVersion('a');
    final account = await vaultNamed('account', otherPassword);
    await account.putAll([
      host('web', group: 'Prod').copyWith(name: 'another one'),
      const GroupEntry(id: 'theirs', name: 'Prod', port: 22),
    ]);
    await mine.switchTo(
      vaultId: account.vaultId,
      kdf: account.kdf,
      wrapPw: account.wrapPw,
      vaultKey: await keyOf(account, otherPassword),
      account: const SyncAccount(
        server: 'https://sync.example.test',
        email: 'user@example.test',
        deviceId: 'd',
        deviceName: 'n',
        token: '',
      ),
      records: account.storedRecords,
      cursor: 1,
      bringEntries: true,
    );
    expect(await storedIn(mine, otherPassword), contains(asWrittenByTheNewerVersion('web', 'Prod (2)')));
  });

  test('a host that differs only in what a newer version wrote is not taken for a duplicate', () async {
    final mine = await vaultFromANewerVersion('a');
    final account = await vaultNamed('account', otherPassword);
    await account.putAll([host('web', group: 'Prod'), const GroupEntry(id: 'id-prod', name: 'Prod', port: 2222)]);
    await mine.switchTo(
      vaultId: account.vaultId,
      kdf: account.kdf,
      wrapPw: account.wrapPw,
      vaultKey: await keyOf(account, otherPassword),
      account: const SyncAccount(
        server: 'https://sync.example.test',
        email: 'user@example.test',
        deviceId: 'd',
        deviceName: 'n',
        token: '',
      ),
      records: account.storedRecords,
      cursor: 1,
      bringEntries: true,
    );
    expect(await storedIn(mine, otherPassword), contains(asWrittenByTheNewerVersion('web', 'Prod')));
  });

  test('an entry edited since the unlock keeps it too, through a deletion with undo and through joining', () async {
    final mine = await vaultFromANewerVersion('a');
    HostEntry web() => mine.hosts.single;
    await mine.put(web().copyWith(name: 'front'));
    final deleted = web();
    await mine.delete(deleted.id);
    await mine.put(deleted);
    expect(await storedIn(mine, password), contains(asWrittenByTheNewerVersion('front', 'Prod')));

    await moveGroup(mine, 'Prod', 'Live');
    final account = await vaultNamed('account', otherPassword);
    await mine.switchTo(
      vaultId: account.vaultId,
      kdf: account.kdf,
      wrapPw: account.wrapPw,
      vaultKey: await keyOf(account, otherPassword),
      account: const SyncAccount(
        server: 'https://sync.example.test',
        email: 'user@example.test',
        deviceId: 'd',
        deviceName: 'n',
        token: '',
      ),
      records: account.storedRecords,
      cursor: 1,
      bringEntries: true,
    );
    expect(await storedIn(mine, otherPassword), contains(asWrittenByTheNewerVersion('front', 'Live')));
  });

  test('undoing a deletion brings back what a newer version wrote', () async {
    final vault = await vaultFromANewerVersion('a');
    final takeBack = await deleteGroupWithHosts(vault, 'Prod');
    await takeBack();
    expect(await storedIn(vault, password), contains(asWrittenByTheNewerVersion('web', 'Prod')));
  });
}
