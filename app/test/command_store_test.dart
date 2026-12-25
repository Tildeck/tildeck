import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/vault/command_store.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'test_secrets.dart';

void main() {
  late File file;
  late Vault vault;
  late String password;
  late CommandStore store;

  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('tildeck-store');
    addTearDown(() => dir.delete(recursive: true));
    file = File('${dir.path}/vault.json');
    password = testSecret();
    vault = Vault(crypto: VaultCrypto.load(), resolveFile: () async => file);
    await vault.load();
    await vault.create(password);
    for (final name in ['web', 'db']) {
      await vault.put(HostEntry(id: name, name: name, host: '$name.example.com', username: 'ops'));
    }
    store = CommandStore(vault);
    addTearDown(store.dispose);
  });

  List<String> of(String host) => [for (final c in store.commands(hostId: host)) c.command];

  test('commands are kept encrypted for each host, each once, and are there after a restart', () async {
    store
      ..add('web', 'systemctl status nginx')
      ..add('web', 'df -h')
      ..add('db', 'pg_isready')
      ..add('web', 'systemctl status nginx');
    expect(of('web'), hasLength(2), reason: 'offered at once, before they are saved');
    await store.save();
    expect(await file.readAsString(), isNot(contains('nginx')));

    final again = Vault(crypto: VaultCrypto.load(), resolveFile: () async => file);
    await again.load();
    await again.unlock(password);
    final reopened = CommandStore(again);
    addTearDown(reopened.dispose);
    expect({for (final c in reopened.commands(hostId: 'web')) c.command}, {'systemctl status nginx', 'df -h'});
    expect({for (final c in reopened.commands()) c.hostId}, {'web', 'db'});
  });

  test('a host keeps its newest commands, up to the limit', () async {
    for (var i = 0; i < CommandStore.perHost + 20; i++) {
      store.add('web', 'echo $i');
    }
    await store.save();
    final kept = vault.commandHistories.single.commands;
    expect(kept, hasLength(CommandStore.perHost));
    expect(kept.last.command, 'echo ${CommandStore.perHost + 19}');
    store.add('web', 'x' * CommandStore.maxCharacters);
    await store.save();
    expect(vault.commandHistories.single.commands, hasLength(1));
  });

  test('nothing is kept while it is off, and clearing leaves nothing', () async {
    store.add('web', 'uptime');
    await store.save();
    await store.clear();
    expect(vault.commandHistories, isEmpty);
    expect(store.commands(), isEmpty);

    await vault.put(vault.preferences.copyWith(saveCommands: false));
    store.add('web', 'whoami');
    await store.save();
    expect(vault.commandHistories, isEmpty);
    expect(of('web'), isEmpty);
  });

  test('a save after one that could not be written writes what is missing', () async {
    final kept = await file.rename('${file.path}.kept');
    await Directory('${file.path}/in the way').create(recursive: true);
    store.add('web', 'uptime');
    await expectLater(store.save(), throwsA(isA<FileSystemException>()));
    await expectLater(store.save(), throwsA(isA<FileSystemException>()));
    await Directory(file.path).delete(recursive: true);
    await kept.rename(file.path);
    await store.save();
    expect(await file.readAsString(), contains(vault.commandHistories.single.id));
  });

  test('a save during another one ends with it, and says that it failed', () async {
    store.add('web', 'uptime');
    var ended = false;
    final earlier = store.save().whenComplete(() => ended = true);
    await store.save();
    expect(ended, isTrue);
    await earlier;

    await file.delete();
    await Directory('${file.path}/in the way').create(recursive: true);
    store.add('web', 'whoami');
    final failing = expectLater(store.save(), throwsA(isA<FileSystemException>()));
    await expectLater(store.save(), throwsA(isA<FileSystemException>()));
    await failing;
    await Directory(file.path).delete(recursive: true);
    await store.save();
    expect(await file.readAsString(), contains(vault.commandHistories.single.id));
  });

  test('a command run while the vault is locked is saved after it opens', () async {
    vault.lock();
    store.add('web', 'uptime');
    await store.save();
    await vault.unlock(password);
    await store.save();
    expect(vault.commandHistories.single.commands.single.command, 'uptime');
  });

  test('the commands of a deleted host go with it', () async {
    store.add('web', 'uptime');
    await store.save();
    await vault.delete('web');
    store.add('db', 'pg_isready');
    await store.save();
    expect(vault.commandHistories.single.hostId, 'db');
  });

  test('the password of an identity is left out of the history of a server, a word shorter than it is not', () async {
    final secret = testSecret(), short = testSecret().substring(0, 4);
    final session = TerminalSession(const ConnectionTarget(host: 'web.example.com', port: 22, username: 'ops'))
      ..vault = vault
      ..history = ['mysql -p$secret', 'su $short'];
    addTearDown(session.dispose);
    await vault.putAll([
      IdentityEntry(id: 'a', name: 'Database', username: 'root', password: secret),
      IdentityEntry(id: 'b', name: 'Lab', username: 'root', password: short),
    ]);
    expect(session.history.length, 1);
    expect(session.history.single == 'su $short', isTrue);
  });

  test('a command run just before the vault locks is saved with it', () async {
    store.add('web', 'uptime');
    vault.lock();
    await vault.unlock(password);
    expect(vault.commandHistories.single.commands.single.command, 'uptime');
  });

  test('commands run while locked never enter another vault', () async {
    vault.lock();
    store.add('web', 'uptime');
    await vault.erase();
    await vault.create(password);
    await store.save();
    expect(vault.commandHistories, isEmpty);
    expect(of('web'), isEmpty);
  });
}
