import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/ui/command_history.dart';
import 'package:tildeck/ui/session_tab.dart';
import 'package:tildeck/vault/command_store.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'log_support.dart';
import 'test_secrets.dart';

void main() {
  late File file;
  late PersonalVault vault;
  late String password;
  late CommandStore store;

  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('tildeck-store');
    addTearDown(() => dir.delete(recursive: true));
    file = File('${dir.path}/vault.json');
    password = testSecret();
    vault = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => file);
    addTearDown(() => vault.flush());
    await vault.load();
    await vault.create(password);
    for (final name in ['web', 'db']) {
      await vault.put(HostEntry(id: name, name: name, host: '$name.example.com', username: 'ops'));
    }
    store = CommandStore(vault);
    addTearDown(() {
      store.dispose();
      return store.save();
    });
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

    final again = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => file);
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

  test('the commands of a shared host stay while its vault is not on this device', () async {
    await vault.put(
      const CommandHistoryEntry(
        id: 'shared',
        hostId: 'production/web',
        device: '',
        commands: [(command: 'uptime', at: 1)],
      ),
    );
    store.add('db', 'pg_isready');
    await store.save();
    expect({for (final history in vault.commandHistories) history.hostId}, {'production/web', 'db'});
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
    final shown = recentCommands(session);
    expect(shown.length, 1);
    expect(shown.single == 'su $short', isTrue);
  });

  test('a saved password in a command that another device kept is shown for no host', () async {
    final ssh = testSecret(), telnet = testSecret(), group = testSecret(), root = testSecret();
    await vault.putAll([
      IdentityEntry(id: 'root', name: 'Root', username: 'root', password: root),
      GroupEntry(id: 'lab', name: 'Lab', password: group),
      HostEntry(
        id: 'web',
        name: 'web',
        host: 'web.example.com',
        username: 'ops',
        password: ssh,
        telnet: TelnetAccess(password: telnet),
      ),
      const HostEntry(id: 'db', name: 'db', host: 'db.example.com', username: 'ops', group: 'Lab'),
      for (final (host, passwords) in [
        ('web', [ssh, telnet, root]),
        ('db', [group, root]),
      ])
        CommandHistoryEntry(
          id: 'other-$host',
          hostId: host,
          device: 'other',
          commands: [
            for (final password in passwords) (command: 'mysql -p$password', at: 1),
            (command: 'uptime', at: 2),
          ],
        ),
    ]);
    expect([for (final saved in store.commands()) saved.command.contains('mysql')], [false, false]);
    expect((of('web').length, of('db').length), (1, 1));
  });

  test('a saved command is offered as it can be seen, once, and without a password that was broken up', () async {
    final secret = testSecret();
    await vault.putAll([
      vault.entry<HostEntry>('web')!.copyWith(password: () => secret),
      CommandHistoryEntry(
        id: 'earlier',
        hostId: 'web',
        device: 'other',
        commands: [
          (command: 'mysql -p${secret.substring(0, 4)}\u200b${secret.substring(4)}', at: 1),
          (command: 'up\u202etime\u2028\u200d', at: 2),
          (command: 'uptime', at: 3),
        ],
      ),
    ]);
    expect(of('web').length, 1);
    expect(of('web').single, 'uptime');
  });

  test('a password saved in one entry of a server is known on every other entry with its address', () async {
    final secret = testSecret(), elsewhere = testSecret();
    final command = 'mysql -p$secret', other = 'mysql -p$elsewhere';
    await vault.putAll([
      vault.entry<HostEntry>('db')!.copyWith(password: () => elsewhere),
      HostEntry(id: 'root', name: 'web as root', host: 'Web.Example.com ', username: 'root', password: secret),
    ]);
    final (logs, _) = await newLogs();
    final log = await logs.start(label: 'web');
    final session = TerminalSession(const ConnectionTarget(host: 'web.example.com', username: 'ops', hostId: 'web'))
      ..vault = vault
      ..history = [command, other]
      ..log = log;
    final tab = TerminalTab(session);
    addTearDown(session.dispose);
    expect(recentCommands(session).single == other, isTrue);
    session.terminal.write('\x1b]2;$command\x07');
    expect(tab.program == null, isTrue);
    log.add('$command;');
    await log.close();
    expect(await onlyTextIn(logs) == 'mysql -p********;', isTrue);
    store
      ..add('web', command)
      ..add('web', other);
    expect(of('web').single == other, isTrue);
  });

  test('a password saved while a session is recorded stays out of its log, also after the vault locks', () async {
    final (logs, _) = await newLogs();
    final log = await logs.start(label: 'web');
    final session = TerminalSession(const ConnectionTarget(host: 'web.example.com', username: 'ops', hostId: 'web'))
      ..vault = vault
      ..log = log;
    addTearDown(session.dispose);
    final identity = testSecret(), host = testSecret();
    await vault.put(IdentityEntry(id: 'a', name: 'Database', username: 'root', password: identity));
    await vault.put(vault.entry<HostEntry>('web')!.copyWith(password: () => host));
    vault.lock();
    log.add('$identity and $host.');
    await log.close();
    expect(await onlyTextIn(logs) == '******** and ********.', isTrue);
  });

  test('a title with the password of an identity that came while the vault was locked is not shown after it', () async {
    final secret = testSecret();
    await vault.put(IdentityEntry(id: 'a', name: 'Database', username: 'root', password: secret));
    final session = TerminalSession(const ConnectionTarget(host: 'web.example.com', username: 'ops'))..vault = vault;
    final tab = TerminalTab(session);
    addTearDown(session.dispose);
    vault.lock();
    session.terminal.write('\x1b]2;mysql -p$secret\x07');
    await vault.unlock(password);
    expect(tab.program == null, isTrue);
    session.terminal.write('\x1b]2;vim\x07');
    expect(tab.program, 'vim');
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
