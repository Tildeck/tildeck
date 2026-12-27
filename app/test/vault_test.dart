import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/password_rules.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'own_vault_support.dart';
import 'test_secrets.dart';

final password = testSecret();

late Directory dir;
File get vaultFile => File('${dir.path}/vault.json');

PersonalVault openVault() => PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => vaultFile);

Future<PersonalVault> newVault() async {
  final vault = openVault();
  await vault.load();
  await vault.create(password);
  return vault;
}

Future<PersonalVault> reopen() async {
  final vault = openVault();
  await vault.load();
  return vault;
}

final host = HostEntry(
  id: 'host-1',
  name: 'Production web',
  group: 'Production',
  host: 'prod-web-01.example.com',
  username: 'deploy',
  password: testSecret(),
);

/// The private key's material, new for each run, in an OpenSSH frame.
final keyMaterial = testSecret();
final key = KeyEntry(
  id: 'key-1',
  name: 'Laptop',
  privateKey: '-----BEGIN OPENSSH PRIVATE KEY-----\n$keyMaterial\n-----END OPENSSH PRIVATE KEY-----',
);

Map<String, dynamic> readFile() => jsonDecode(vaultFile.readAsStringSync()) as Map<String, dynamic>;
void writeFile(Map<String, dynamic> j) => vaultFile.writeAsStringSync(jsonEncode(j));
Map<String, dynamic> recordOf(Map<String, dynamic> j, String id) =>
    (j['records'] as List).cast<Map<String, dynamic>>().firstWhere((r) => r['id'] == id);

Future<PersonalVault> synced() async {
  final j = readFile();
  for (final r in (j['records'] as List).cast<Map<String, dynamic>>()) {
    r['dirty'] = false;
  }
  writeFile(j);
  final vault = await reopen();
  await vault.unlock(password);
  return vault;
}

void main() {
  setUp(() async => dir = await Directory.systemTemp.createTemp('tildeck-vault'));
  tearDown(() => dir.delete(recursive: true));

  test('a new vault opens with the master password and nothing else', () async {
    final vault = await newVault();
    expect(vault.status, VaultStatus.unlocked);
    await vault.put(host);
    await vault.put(key);
    vault.lock();
    expect(vault.hosts, isEmpty, reason: 'locking forgets every decrypted entry');

    final again = await reopen();
    expect(again.status, VaultStatus.locked);
    final sw = Stopwatch()..start();
    expect(await again.unlock('wrong-password-entirely'), isFalse);
    sw.stop();
    // ignore: avoid_print
    print('unlock attempt (Argon2id, ops 3, 64 MiB): ${sw.elapsedMilliseconds} ms');
    expect(again.status, VaultStatus.locked);
    expect(await again.unlock(password), isTrue);
    expect(again.hosts.single.host, host.host);
    expect(again.hosts.single.password == host.password, isTrue, reason: 'the saved password');
    expect(again.keys.single.privateKey == key.privateKey, isTrue, reason: 'the private key');
  });

  test('adopting a synced vault never replaces a vault that is here', () async {
    final first = await newVault();
    await first.put(host);
    first.lock();
    final before = await vaultFile.readAsString();
    final crypto = await VaultCrypto.load();
    final keys = await crypto.deriveKeys(password, first.kdf);
    final vaultKey = crypto.unwrapVaultKey(keys.keyEncryptionKey, first.wrapPw, first.vaultId);
    keys.dispose();
    await expectLater(
      first.adopt(
        vaultId: VaultCrypto.newId(),
        kdf: first.kdf,
        wrapPw: first.wrapPw,
        vaultKey: vaultKey,
        account: SyncAccount(
          server: 'https://s.example.test',
          email: 'e@example.test',
          deviceId: 'd',
          deviceName: 'n',
          token: testSecret(),
        ),
      ),
      throwsStateError,
    );
    vaultKey.dispose();
    expect(await vaultFile.readAsString(), before);
    expect(first.status, VaultStatus.locked);
  });

  test('the vault file holds no plaintext', () async {
    final vault = await newVault();
    await vault.put(host);
    await vault.put(key);
    final stored = vaultFile.readAsStringSync();
    // Named by field: a value in a failure message would print a secret.
    for (final (field, value) in [
      ('the master password', password),
      ('the host name', host.name),
      ('the group', host.group),
      ('the address', host.host),
      ('the username', host.username),
      ('the saved password', host.password!),
      ('the key name', key.name),
      ('the private key', keyMaterial),
      ('the key frame', 'BEGIN OPENSSH'),
      ('the username', 'deploy'),
    ]) {
      expect(stored.contains(value), isFalse, reason: '$field must not appear in the vault file');
    }
  });

  test('a changed ciphertext is detected and left untouched', () async {
    final vault = await newVault();
    await vault.put(host);
    final j = readFile();
    final ct = base64.decode(recordOf(j, host.id)['ct'] as String);
    ct[ct.length - 1] ^= 1;
    recordOf(j, host.id)['ct'] = base64.encode(ct);
    writeFile(j);

    final again = await reopen();
    expect(await again.unlock(password), isTrue);
    expect(again.hosts, isEmpty);
    expect(again.damaged, [host.id]);
  });

  test('a ciphertext moved to another record, or replayed as a newer version, is refused', () async {
    final first = await newVault();
    await first.put(host);
    await first.put(key);
    final oldVersion = Map<String, dynamic>.of(recordOf(readFile(), host.id));
    final vault = await synced();
    await vault.put(HostEntry(id: host.id, name: 'Renamed', host: host.host, username: host.username));

    // Swap the two records' ciphertexts.
    final j = readFile();
    final a = recordOf(j, host.id), b = recordOf(j, key.id);
    for (final field in ['nonce', 'ct']) {
      final t = a[field];
      a[field] = b[field];
      b[field] = t;
    }
    writeFile(j);
    var again = await reopen();
    expect(await again.unlock(password), isTrue);
    expect(again.damaged.toSet(), {host.id, key.id});

    // Put the old version's ciphertext back under the current version number.
    final k = readFile();
    final current = recordOf(k, host.id);
    expect(current['version'], oldVersion['version'] + 1);
    current['nonce'] = oldVersion['nonce'];
    current['ct'] = oldVersion['ct'];
    writeFile(k);
    again = await reopen();
    expect(await again.unlock(password), isTrue);
    expect(again.damaged, contains(host.id));
  });

  test('deleting keeps a tombstone with only its marker, at the next version', () async {
    final first = await newVault();
    await first.put(host);
    await first.put(key);
    // Never synced: the change stays the record's first version.
    await first.delete(key.id);
    expect(recordOf(readFile(), key.id)['version'], 1);

    final vault = await synced();
    await vault.delete(host.id);
    expect(vault.hosts, isEmpty);
    final record = recordOf(readFile(), host.id);
    expect(record['deleted'], isTrue);
    expect(record['version'], 2);
    expect(record['dirty'], isTrue);
    // The marker proves the deletion; it holds nothing of the host.
    final marker = base64.decode(record['ct'] as String);
    expect(marker.length, lessThan(64), reason: '{"deleted":true} and the AEAD tag');
    expect(vaultFile.readAsStringSync(), isNot(contains('prod-web-01')));
  });

  test("snippets and a host's startup snippet are kept in the vault", () async {
    final vault = await newVault();
    const snippet = SnippetEntry(id: 'snip-1', name: 'Restart web', command: 'sudo systemctl restart nginx');
    await vault.put(snippet);
    await vault.put(
      HostEntry(id: 'host-2', name: 'Web', host: 'web.example.com', username: 'ops', startupSnippetId: 'snip-1'),
    );
    expect(vaultFile.readAsStringSync().contains('systemctl'), isFalse, reason: 'snippets are encrypted too');
    final again = await reopen();
    expect(await again.unlock(password), isTrue);
    expect(again.snippets.single.command, snippet.command);
    expect(again.hosts.single.startupSnippetId, 'snip-1');
  });

  test('a record of a type from a newer version is kept, not shown, and not called damaged', () async {
    final vault = await newVault();
    await vault.put(host);
    final j = readFile();
    final crypto = await VaultCrypto.load();
    final kdf = KdfParams.fromJson(j['kdf'] as Map<String, dynamic>);
    final keys = await crypto.deriveKeys(password, kdf);
    final vaultKey = crypto.unwrapVaultKey(
      keys.keyEncryptionKey,
      Sealed.fromJson(j['wrap_pw'] as Map<String, dynamic>),
      j['vault_id'] as String,
    );
    keys.dispose();
    final plain = utf8.encode(
      jsonEncode({
        'v': 1,
        'type': 'a_type_from_the_future',
        'data': {'local': 8080},
      }),
    );
    final sealed = crypto.encryptRecord(vaultKey, j['vault_id'] as String, 'future-1', 1, Uint8List.fromList(plain));
    vaultKey.dispose();
    (j['records'] as List).add({'id': 'future-1', 'version': 1, 'deleted': false, ...sealed.toJson(), 'dirty': false});
    writeFile(j);

    final again = await reopen();
    expect(await again.unlock(password), isTrue);
    expect(again.damaged, isEmpty);
    expect(again.hosts.single.name, host.name);
    await again.put(HostEntry(id: 'host-3', name: 'Another', host: 'b.example.com', username: 'ops'));
    expect(recordOf(readFile(), 'future-1')['ct'], sealed.toJson()['ct'], reason: 'kept untouched');
  });

  test('an edit here keeps the fields a newer version added', () async {
    final vault = await newVault();
    await vault.put(UnknownEntry(id: host.id, type: 'host', data: {...host.dataJson(), 'wake_on_lan': 'on'}));
    vault.lock();
    await vault.unlock(password);
    await vault.put(HostEntry(id: host.id, name: 'Renamed', host: host.host, username: host.username));
    final crypto = await VaultCrypto.load();
    final record = vault.storedRecords.single;
    final keys = (await vault.passwordKeys(password))!;
    final vaultKey = crypto.unwrapVaultKey(keys.keyEncryptionKey, vault.wrapPw, vault.vaultId);
    final doc =
        jsonDecode(
              utf8.decode(crypto.decryptRecord(vaultKey, vault.vaultId, record.id, record.version, record.sealed!)),
            )
            as Map<String, dynamic>;
    final data = doc['data'] as Map<String, dynamic>;
    expect(data['name'], 'Renamed');
    expect(data['wake_on_lan'], 'on');
    expect(data['password'], isNull, reason: 'a field this version knows is cleared when the user clears it');
  });

  test('a damaged vault file is reported, and moved aside to start again', () async {
    vaultFile.writeAsStringSync('{"format": 2, "vault_id": ');
    final vault = await reopen();
    expect((vault.status, vault.problem), (VaultStatus.unreadable, VaultProblem.damaged));
    final kept = await vault.setAside();
    expect(File(kept).readAsStringSync(), '{"format": 2, "vault_id": ');
    expect((vault.status, vault.problem), (VaultStatus.missing, null));
    await vault.create(password);
    expect(await (await reopen()).unlock(password), isTrue);
  });

  test('a vault file from a newer version is reported and never touched', () async {
    await newVault();
    writeFile(readFile()..['format'] = PersonalVault.formatVersion + 1);
    final before = vaultFile.readAsStringSync();
    final vault = await reopen();
    expect((vault.status, vault.problem), (VaultStatus.unreadable, VaultProblem.newerVersion));
    await expectLater(vault.setAside(), throwsStateError);
    expect(vaultFile.readAsStringSync(), before);
  });

  test('a vault another running copy has open is not opened, until that copy is gone', () async {
    (await newVault()).dispose();
    final script = File('${dir.path}/hold.dart')
      ..writeAsStringSync('''
import 'dart:io';
Future<void> main(List<String> args) async {
  final file = await File(args.single).open(mode: FileMode.append);
  await file.lock(FileLock.exclusive);
  print('held');
  await stdin.first;
}
''');
    final dart = '${Platform.environment['FLUTTER_ROOT']}/bin/cache/dart-sdk/bin/dart';
    final other = await Process.start(dart, [script.path, '${vaultFile.path}.lock']);
    final said = await other.stdout.transform(utf8.decoder).first;
    expect(said.trim(), 'held');

    final vault = await reopen();
    expect((vault.status, vault.problem), (VaultStatus.unreadable, VaultProblem.openElsewhere));

    other.stdin.writeln();
    await other.exitCode;
    await vault.load();
    expect((vault.status, vault.problem), (VaultStatus.locked, null));
  });

  test('a write that was cut short leaves nothing behind', () async {
    await newVault();
    final leftover = File('${vaultFile.path}.12345.tmp')..writeAsStringSync('half');
    await reopen();
    expect(leftover.existsSync(), isFalse);
    expect(vaultFile.existsSync(), isTrue);
  });

  test('a large vault that changes while it is written ends up on disk as it is in memory', () async {
    final vault = await newVault();
    SnippetEntry long(int i, String mark) => SnippetEntry(id: 's$i', name: '$mark $i', command: '$i' * 90000);
    vault.putAll([for (var i = 0; i < 8; i++) long(i, 'first')]).ignore();
    await vault.putAll([long(3, 'later')], deleting: ['s5']);
    final again = await reopen();
    expect(await again.unlock(password), isTrue);
    expect(again.damaged, isEmpty);
    expect(
      {for (final s in again.snippets) (s.name, s.command)},
      {for (final s in vault.snippets) (s.name, s.command)},
    );
    expect(again.snippets, hasLength(7));
  });

  test('erasing deletes the vault here, locked or not, and a new one can be made', () async {
    for (final locked in [true, false]) {
      final vault = await newVault();
      await vault.put(host);
      if (locked) vault.lock();
      await vault.erase();
      expect(vault.status, VaultStatus.missing);
      expect(vault.hosts, isEmpty);
      expect(vaultFile.existsSync(), isFalse);
    }
    final again = await newVault();
    expect(again.hosts, isEmpty);
  });

  test('host keys live in the vault; the old plain file is imported once', () async {
    final vault = await newVault();
    final known = VaultKnownHosts(vault);
    const keyA = KnownHost(type: 'ssh-ed25519', fingerprint: 'SHA256:aaaa');
    const keyB = KnownHost(type: 'ssh-ed25519', fingerprint: 'SHA256:bbbb');
    expect(await known.checkOwn('Example.com', 22, keyA), HostKeyStatus.unknown);
    await known.trustOwn('example.com', 22, keyA);
    expect(await known.checkOwn('EXAMPLE.com', 22, keyA), HostKeyStatus.trusted);
    expect(await known.checkOwn('example.com', 22, keyB), HostKeyStatus.changed);
    expect(await known.checkOwn('example.com', 2222, keyA), HostKeyStatus.unknown);
    await known.trustOwn('example.com', 22, keyB);
    expect(vault.knownHosts, hasLength(1), reason: 'replacing a key keeps one record per host');

    final legacy = File('${dir.path}/known_hosts.json')
      ..writeAsStringSync(
        jsonEncode({
          'old.example.com:2222': {'type': 'ssh-rsa', 'fingerprint': 'SHA256:cccc'},
        }),
      );
    expect(await known.importLegacyFile(legacy), 1);
    expect(legacy.existsSync(), isFalse);
    expect(
      await known.checkOwn('old.example.com', 2222, const KnownHost(type: 'ssh-rsa', fingerprint: 'SHA256:cccc')),
      HostKeyStatus.trusted,
    );
    expect(vaultFile.readAsStringSync().contains('old.example.com'), isFalse);
  });

  test('master passwords: at least 12 characters, and not a common one', () {
    final common = CommonPasswords(
      File(
        'assets/security/common-passwords.txt',
      ).readAsLinesSync().where((l) => l.isNotEmpty && !l.startsWith('#')).toSet(),
    );
    expect(checkMasterPassword('short-pass', common), PasswordProblem.tooShort);
    expect(checkMasterPassword('1q2w3e4r5t6y', common), PasswordProblem.common);
    expect(checkMasterPassword('Q1W2E3R4T5Y6', common), PasswordProblem.common, reason: 'case does not matter');
    expect(checkMasterPassword(password, common), isNull);
  });
  test('with the vault locked, a trusted server is never taken for a new one', () async {
    final vault = await newVault();
    final known = VaultKnownHosts(vault);
    const trusted = KnownHost(type: 'ssh-ed25519', fingerprint: 'SHA256:aaaa');
    const other = KnownHost(type: 'ssh-ed25519', fingerprint: 'SHA256:bbbb');
    await known.trustOwn('files.example.com', 22, trusted);
    await known.trustOwn('held.example.com', 22, trusted);
    known.hold('a tab', [ownAddress('held.example.com', 22), ownAddress('new.example.com', 22)]);
    vault.lock();

    HostKeyStatus? status;
    final checked = known.checkOwn('files.example.com', 22, other).then((s) => status = s);
    expect(await known.checkOwn('held.example.com', 22, other), HostKeyStatus.changed);
    expect(await known.checkOwn('new.example.com', 22, other), HostKeyStatus.unknown);
    expect(status, isNull, reason: 'it waits for the unlock');
    await vault.unlock(password);
    await checked;
    expect(status, HostKeyStatus.changed);
  });

  group('entries that are written all or none', () {
    const web = HostEntry(id: 'web', name: 'Web', host: 'web.test', username: 'ops');
    const db = HostEntry(id: 'db', name: 'Database', host: 'db.test', username: 'ops');
    Iterable<String> names(PersonalVault vault) => vault.hosts.map((host) => host.name);
    Future<PersonalVault> fromDisk() async {
      final vault = await reopen();
      await vault.unlock(password);
      return vault;
    }

    test('are seen by nobody before they are on the disk', () async {
      final vault = await newVault();
      final writing = vault.addAllOrNone([web, db]);
      expect(vault.hosts, isEmpty);
      expect(vault.dirtyRecords, isEmpty);
      var shown = 0;
      vault.addListener(() => shown++);
      await writing;
      expect(names(vault), ['Database', 'Web']);
      expect((vault.waitingChanges, shown), (2, 1));
    });

    test('stand beside what is changed while they are written', () async {
      final vault = await newVault();
      await vault.put(host);
      final writing = vault.addAllOrNone([web, db]);
      final other = vault.put(host.copyWith(name: 'Renamed'));
      await other;
      await writing;
      expect(names(vault), ['Database', 'Renamed', 'Web']);
      expect(names(await fromDisk()), ['Database', 'Renamed', 'Web']);
    });

    test('come in full from two imports at once, and are written once each', () async {
      final vault = await newVault();
      var writes = 0;
      await IOOverrides.runZoned(
        () => Future.wait([
          vault.addAllOrNone([web]),
          vault.addAllOrNone([db]),
          vault.put(host),
        ]).timeout(const Duration(seconds: 10)),
        createFile: (path) {
          if (path.endsWith('.tmp')) writes++;
          return Zone.root.run(() => File(path));
        },
      );
      expect(names(vault), ['Database', 'Production web', 'Web']);
      expect(names(await fromDisk()), ['Database', 'Production web', 'Web']);
      expect(writes, 3);
    });

    test('are written after an earlier import, though the vault is locked before their turn', () async {
      final vault = await newVault();
      final writing = Future.wait([
        vault.addAllOrNone([web]),
        vault.addAllOrNone([db]),
      ]).timeout(const Duration(seconds: 10));
      vault.lock();
      await writing;
      expect(names(await fromDisk()), ['Database', 'Web']);
    });

    test('know the deletion that was sent while they were written', () async {
      final vault = await newVault();
      await vault.put(web);
      await vault.delete('web');
      final deletion = vault.dirtyRecords.single;
      final writing = vault.addAllOrNone([web]);
      vault.sending(vault.dirtyRecords);
      await writing;
      expect(vault.dirtyRecords.single.sentEarlier, contains(deletion.nonce));
      expect(recordOf(readFile(), 'web')['sent_earlier'], [deletion.nonce]);
    });

    test('are there after a lock in the middle, also when closing saves something else', () async {
      final vault = await newVault();
      vault.beforeClosing.add(() => vault.put(host).ignore());
      final writing = vault.addAllOrNone([web, db]);
      vault.lock();
      await writing;
      expect(vault.hosts, isEmpty);
      expect(await vault.unlock(password), isTrue);
      expect(names(vault), ['Database', 'Production web', 'Web']);
      expect(names(await fromDisk()), ['Database', 'Production web', 'Web']);
    });

    test('join what changed or was deleted after they were written and before they are shown', () async {
      final vault = await newVault();
      await vault.putAll([web, db, host]);
      var turns = 0;
      await vault.putAllOrNone(
        [web.copyWith(group: 'Live'), db.copyWith(group: 'Live')],
        deleting: [host.id],
        togetherWith: () async {
          turns++;
          vault
            ..put(web.copyWith(username: 'root')).ignore()
            ..delete('db').ignore()
            ..put(host.copyWith(name: 'Renamed')).ignore();
        },
      );
      await vault.flush();
      for (final seen in [vault, await fromDisk()]) {
        expect([for (final h in seen.hosts) (h.id, h.group, h.username)], [('web', 'Live', 'root')]);
      }
      expect(turns, 1);
    });

    test('go with a vault that is erased in the middle', () async {
      final vault = await newVault();
      final writing = expectLater(vault.addAllOrNone([web, db]), throwsStateError);
      await vault.erase();
      await writing;
      expect((vault.status, vaultFile.existsSync()), (VaultStatus.missing, false));
      expect(vault.storedRecords, isEmpty);
    });
  });
}
