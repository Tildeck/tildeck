import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/database/database_connection.dart';
import 'package:tildeck/database/database_editor.dart';
import 'package:tildeck/database/database_kind.dart';
import 'package:tildeck/database/docker_databases.dart';
import 'package:tildeck/database/server_databases.dart';
import 'package:tildeck/ssh/server_link.dart';
import 'package:tildeck/ssh/ssh_connector.dart' show ConnectException;
import 'package:tildeck/vault/known_passwords.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/take_back.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'fake_database.dart';
import 'shell_harness.dart' show FakeConnection;
import 'test_secrets.dart';

void main() {
  late FakeServer server;
  late PersonalVault vault;
  late ServerDatabases databases;
  final master = testSecret();

  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('databases');
    addTearDown(() => dir.delete(recursive: true));
    vault = PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/vault.json'));
    await vault.load();
    await vault.create(master);
    await vault.put(const HostEntry(id: 'web', name: 'Web', host: 'web.test', username: 'ops'));
    server = FakeServer();
    databases = ServerDatabases(
      server.link,
      vault: vault,
      hostId: 'web',
      accessTo: server.accessTo,
      docker: server.docker,
    );
    addTearDown(databases.dispose);
    await databases.find();
  });

  Future<DatabaseEntry> connected({String container = 'shop-db-1'}) async {
    await databases.chooseContainer(databases.containers!.singleWhere((other) => other.name == container));
    await databases.connect(databases.draft!, save: true);
    expect(databases.problem, isNull);
    return databases.saved.last;
  }

  SignInDraft filledWith(DatabaseSignIn signIn) {
    final (:place, signIn: _, :saved, :isEdit) = databases.draft!;
    return (place: place, signIn: signIn, saved: saved, isEdit: isEdit);
  }

  test('a container brings its own settings, and connecting keeps them', () async {
    await databases.chooseContainer(databases.containers!.first);
    expect(databases.draft!.signIn, (username: 'shop', password: server.docker.settings.password, database: 'shop'));
    expect(databases.saved, isEmpty);

    await databases.connect(databases.draft!, save: true);
    expect(databases.open!.name, 'shop');
    expect(databases.saved.single.isIn(server.docker.running.first), isTrue);
    expect(KnownPasswords(vault, hostId: 'web').areIn('psql: ${server.docker.settings.password}'), isTrue);

    databases.closeDatabase();
    await connected();
    expect(databases.saved, hasLength(1), reason: 'the same database is kept once');
  });

  test('a refused sign-in keeps the form and saves nothing', () async {
    server.refusal = const DatabaseException(DatabaseProblem.refused, 'no');
    await databases.chooseContainer(databases.containers!.first);
    await databases.connect(databases.draft!, save: true);
    expect(databases.problem, isA<DatabaseException>());
    expect(databases.open, isNull);
    expect(databases.draft, isNotNull);
    expect(databases.saved, isEmpty);

    server.refusal = null;
    final typed = testSecret();
    await databases.connect((
      place: databases.draft!.place,
      signIn: (username: 'shop', password: typed, database: 'shop'),
      saved: null,
      isEdit: false,
    ), save: true);
    expect(databases.saved.single.password == typed, isTrue);
  });

  test('a form does not keep its password when the vault locks, and an open database stays open', () async {
    await databases.chooseContainer(databases.containers!.first);
    vault.lock();
    expect(databases.draft, isNull);
    await vault.unlock(master);
    await databases.chooseContainer(databases.containers!.first);
    final connecting = databases.connect(databases.draft!, save: true);
    vault.lock();
    await connecting;
    expect((databases.draft, databases.open, databases.problem, databases.connecting), (null, null, null, false));
    await vault.unlock(master);
    expect(databases.saved, isEmpty);
    await connected();
    vault.lock();
    expect(databases.open, isNotNull);
  });

  test('without the box ticked, or without a saved host, nothing is kept', () async {
    await databases.chooseContainer(databases.containers!.first);
    await databases.connect(databases.draft!, save: false);
    expect(databases.open, isNotNull);
    expect(databases.saved, isEmpty);

    final elsewhere = ServerDatabases(server.link, vault: vault, accessTo: server.accessTo, docker: server.docker);
    addTearDown(elsewhere.dispose);
    expect(elsewhere.maySave, isFalse);
    elsewhere.chooseServer(DatabaseKind.postgres);
    await elsewhere.connect(elsewhere.draft!, save: true);
    expect(elsewhere.open, isNotNull);
    expect(vault.databasesOn('web'), isEmpty);
  });

  test('a saved database is found again after its container was replaced', () async {
    final saved = await connected();
    databases.closeDatabase();
    server.docker.running = [
      databaseContainer('shop_db_1', id: 'another'),
      databaseContainer('blog-db', project: 'blog'),
    ];
    await databases.chooseSaved(saved);
    expect(databases.open!.access.place.container!.id, 'another');
    expect(databases.saved.single.id, saved.id);
  });

  test('a saved database whose container is gone is never sent elsewhere by itself', () async {
    final saved = await connected();
    databases.closeDatabase();
    server.signIns.clear();
    server.docker.running = [databaseContainer('blog-db', project: 'blog')];
    await databases.chooseSaved(saved);
    expect((databases.missing?.id, databases.open), (saved.id, null));
    expect(server.signIns, isEmpty);

    await databases.chooseContainer(server.docker.running.single);
    expect(databases.draft!.signIn.password, server.docker.settings.password);
    expect(server.signIns, isEmpty, reason: 'he looks at the form first');
    await databases.connect(databases.draft!, save: true);
    expect((databases.saved.single.id, databases.saved.single.container), (saved.id, 'blog-db'));
  });

  test('a container of another kind does not take the place of a saved database', () async {
    final saved = await connected();
    databases.closeDatabase();
    server.docker.running = [databaseContainer('blog-db', project: 'blog', kind: DatabaseKind.mysql)];
    await databases.chooseSaved(saved);
    server.docker.settings = (
      addresses: ['172.18.0.4'],
      port: 3306,
      username: 'blog',
      password: testSecret(),
      database: 'blog',
    );
    await databases.chooseContainer(server.docker.running.single);
    expect((databases.draft!.place.port, databases.draft!.signIn.username), (3306, 'blog'));
    await databases.connect(databases.draft!, save: true);
    expect(databases.saved.map((entry) => (entry.kind, entry.username)).toSet(), {
      (DatabaseKind.postgres, 'shop'),
      (DatabaseKind.mysql, 'blog'),
    });
  });

  test('the button of a container opens its saved database', () async {
    await connected();
    databases.closeDatabase();
    await databases.openContainer(server.docker.running.first);
    expect(databases.open?.name, 'shop');
    databases.closeDatabase();
    await databases.openContainer(server.docker.running.last);
    expect((databases.open, databases.draft?.place.container?.name), (null, 'blog-db'));
  });

  test('a container whose button was pressed and that was replaced meanwhile leaves the list to choose from', () async {
    await connected();
    final fromButton = ServerDatabases(
      server.link,
      vault: vault,
      hostId: 'web',
      accessTo: server.accessTo,
      docker: server.docker,
    );
    addTearDown(fromButton.dispose);
    final pressed = server.docker.running.first;
    server.docker.running = [databaseContainer('blog-db', project: 'blog')];
    await fromButton.openContainer(pressed);
    expect(fromButton.missing, isNotNull);
    expect(fromButton.containers!.single.name, 'blog-db');
  });

  test('the form of a container shows what was saved for it, not its settings', () async {
    final saved = await connected();
    databases.closeDatabase();
    final changed = testSecret();
    await vault.put(saved.changedBy({'password': changed}));
    await databases.chooseContainer(databases.containers!.first);
    expect(databases.draft!.signIn.password == changed, isTrue);
    await databases.connect(databases.draft!, save: true);
    expect(databases.saved.single.password == changed, isTrue);
  });

  test('what another device does to a saved database stays when its container is chosen', () async {
    final saved = await connected();
    databases.closeDatabase();
    final changed = testSecret();
    await databases.chooseContainer(databases.containers!.first);
    server.whileConnecting = () => vault.put(saved.changedBy({'password': changed}));
    await databases.connect(databases.draft!, save: true);
    expect(databases.saved.single.password == changed, isTrue);

    databases.closeDatabase();
    await databases.chooseContainer(databases.containers!.first);
    server.whileConnecting = () => vault.delete(saved.id);
    await databases.connect(filledWith((username: 'shop', password: testSecret(), database: 'shop')), save: true);
    expect(databases.open, isNotNull);
    expect(databases.saved, isEmpty);
  });

  test('another account of a container is saved beside the first', () async {
    await connected();
    databases.closeDatabase();
    await databases.chooseContainer(databases.containers!.first);
    final other = (username: 'reports', password: testSecret(), database: 'shop');
    await databases.connect(filledWith(other), save: true);
    expect(databases.saved.map((entry) => entry.username).toSet(), {'shop', 'reports'});
  });

  test('a list that could be read hides an earlier failure', () async {
    final saved = await connected();
    databases.closeDatabase();
    server.docker.problem = const DockerException(DockerTrouble.failed, 'busy');
    await databases.find();
    expect(databases.findingProblem, isNotNull);
    server.docker
      ..problem = null
      ..running = [databaseContainer('blog-db', project: 'blog')];
    await databases.chooseSaved(saved);
    expect((databases.missing?.id, databases.findingProblem), (saved.id, null));
  });

  test('disconnecting everything also drops what waits its turn', () async {
    await connected();
    final browser = databases.open!.browser;
    await pumpEventQueue();
    server.open.last.close();
    final tries = server.signIns.length;
    final waiting = browser.show(customers);
    databases.disconnect();
    await waiting;
    expect((server.signIns.length, browser.loading), (tries, false));
  });

  test('disconnecting everything while the tables are read again opens no other connection', () async {
    await connected();
    final browser = databases.open!.browser;
    await browser.show(customers);
    final tries = server.signIns.length;
    final reading = server.open.last.reading = Completer();
    final again = browser.load();
    await pumpEventQueue();
    databases.disconnect();
    server.open.last.close();
    reading.complete();
    await again;
    expect((server.signIns.length, browser.loading, browser.problem), (tries, false, null));
  });

  test('reading the tables again also reads the rows that are shown', () async {
    await connected();
    final browser = databases.open!.browser;
    await browser.show(customers);
    server.open.last.rowsInTable = 3;
    await browser.load();
    expect((browser.shown!.rows.rows.length, browser.loading), (3, false));
  });

  test('disconnecting everything ends an attempt to open a database', () async {
    await databases.chooseContainer(databases.containers!.first);
    server.whileConnecting = () async => databases.disconnect();
    await databases.connect(databases.draft!, save: true);
    expect((databases.open, databases.connecting, databases.saved.length), (null, false, 0));
    expect(server.open.single.isOpen, isFalse);
  });

  test('a database goes with its host, and comes back with it', () async {
    await connected();
    final takeBack = await changeForNow(vault, deleting: [vault.entry<HostEntry>('web')!]);
    expect(vault.databasesOn('web'), isEmpty);
    await takeBack();
    expect(vault.databasesOn('web'), hasLength(1));

    await vault.delete('web');
    expect(vault.databasesOfDeletedHosts, hasLength(1));
  });

  test('a saved database that is looked for when the vault locks is forgotten', () async {
    final saved = await connected();
    databases.closeDatabase();
    server.docker
      ..running = []
      ..gate = Completer();
    final looking = databases.chooseSaved(saved);
    vault.lock();
    server.docker.gate!.complete();
    await looking;
    expect((databases.missing, databases.draft, databases.preparing), (null, null, null));
  });

  test('opening a saved database changes nothing in the vault', () async {
    final saved = await connected();
    databases.closeDatabase();
    final changed = testSecret();
    server.whileConnecting = () => vault.put(saved.changedBy({'password': changed}));
    await databases.chooseSaved(saved);
    expect(databases.open, isNotNull);
    expect(databases.saved.single.password == changed, isTrue);
    databases.closeDatabase();
    server.whileConnecting = () => vault.delete(saved.id);
    await databases.chooseSaved(databases.saved.single);
    expect(databases.saved, isEmpty);
  });

  test('an edit keeps what another device changed meanwhile', () async {
    final saved = await connected();
    databases.closeDatabase();
    await databases.chooseSaved(saved, edit: true);
    final changed = testSecret();
    server.whileConnecting = () => vault.put(saved.changedBy({'password': changed}));
    final signIn = databases.draft!.signIn;
    final other = (username: signIn.username, password: signIn.password, database: 'archive');
    await databases.connect(filledWith(other), save: true);
    expect(databases.saved.single.database, 'archive');
    expect(databases.saved.single.password == changed, isTrue);

    databases.closeDatabase();
    server.whileConnecting = null;
    await databases.chooseSaved(databases.saved.single, edit: true);
    server.whileConnecting = () => vault.delete(saved.id);
    await databases.connect(filledWith(signIn), save: true);
    expect(databases.open, isNotNull);
    expect(databases.saved, isEmpty, reason: 'it was deleted on another device');
  });

  test('another database of the server opens with the same sign-in and keeps the query', () async {
    await connected();
    databases.open!.sql = 'SELECT 1';
    await pumpEventQueue();
    databases.switchTo('blog');
    expect((databases.open!.name, databases.open!.sql), ('blog', 'SELECT 1'));
    await pumpEventQueue();
    expect(server.signIns.last, (username: 'shop', password: server.docker.settings.password, database: 'blog'));
    expect(server.open.where((database) => database.isOpen), hasLength(1));
  });

  group('the editor', () {
    late DatabaseEditor editor;

    setUp(() async {
      await connected();
      editor = databases.open!.editor;
      await pumpEventQueue();
      server.open.clear();
    });

    test('asks before it runs anything again after a drop', () async {
      await editor.run('BEGIN');
      server.open.single.inTransaction = true;
      await editor.run('UPDATE orders SET total = 0');
      expect(editor.inTransaction, isTrue);
      server.open.single.close();
      await pumpEventQueue();
      expect(editor.lost, LostWork.openTransaction);

      await editor.run('COMMIT');
      expect(server.open.single.ran, hasLength(2), reason: 'nothing runs on another connection by itself');
      await editor.reconnect();
      expect(editor.wasLost, isFalse);
      await editor.run('SELECT 1');
      expect(server.open.last.ran, ['SELECT 1']);
    });

    test('knows of a transaction that only the question after the statement tells', () async {
      server.onOpen = (database) => database.whenAskedForState = () => database.inTransaction = true;
      await editor.run('BEGIN TRANSACTION');
      expect(editor.inTransaction, isTrue);
    });

    test('takes the name and the tables with it when a statement chooses another database', () async {
      final open = databases.open!..sql = 'USE archive';
      final tables = open.browser;
      server.onOpen = (database) => database.answer = (_) => database.database = 'archive';
      await editor.run('USE archive');
      await pumpEventQueue();
      expect((open.name, open.sql), ('archive', 'USE archive'));
      expect(databases.open, same(open));
      expect(open.browser, isNot(same(tables)));
      expect(open.browser.relations, isNotEmpty);
      expect(server.signIns.last.database, 'archive');
      expect(server.open.where((database) => database.isOpen), hasLength(2));

      await editor.run('SELECT 1');
      expect(server.open, hasLength(2), reason: 'the tables are not read again');
      server.open.first.close();
      await pumpEventQueue();
      await editor.reconnect();
      expect(server.signIns.last.database, 'archive');
    });

    test('says that a statement cut off in the middle may have finished', () async {
      server.onOpen = (database) => database.gate = Completer();
      final running = editor.run('DELETE FROM orders');
      await pumpEventQueue();
      server.open.single.close();
      await running;
      expect((editor.lost, editor.running), (LostWork.unknown, false));
    });

    test('stop ends the statement and keeps the connection', () async {
      server.onOpen = (database) => database.gate = Completer();
      final running = editor.run('SELECT pg_sleep(60)');
      await pumpEventQueue();
      await editor.stop();
      await running;
      expect((server.open.single.stops, editor.wasLost, editor.running), (1, false, false));
    });
  });

  group('Docker', () {
    const id = 'b41c5a7d9e204f0c1d7be2a95836c0f1e2d3b4a5968778695a4b3c2d1e0f1234';
    const list = '$id|db|Up 3 days|"shop"|"db"|"1"|"postgres:18"|"5432/tcp"';
    late Map<String, List<(int, String)>> answers;
    final asked = <String>[];

    DockerDatabases docker() => DockerDatabases((command) async {
      asked.add(command);
      final kind = answers.keys.firstWhere(command.contains, orElse: () => fail('unexpected: $command'));
      final left = answers[kind]!;
      final (exitCode, text) = left.length == 1 ? left.single : left.removeAt(0);
      return dockerAnswer(text, exitCode: exitCode);
    });

    setUp(() {
      asked.clear();
      answers = {
        ' ps ': [(0, list)],
        ' context ': [(0, 'unix:///var/run/docker.sock')],
      };
    });

    Matcher fails(DockerTrouble trouble, String message) => throwsA(
      isA<DockerException>().having((e) => e.trouble, 'trouble', trouble).having((e) => e.message, 'message', message),
    );

    test('settings come from the variables of the image, with its defaults', () async {
      final password = '${testSecret()}=b "c"';
      final variables = [
        'POSTGRES_PASSWORD=$password',
        'POSTGRES_USER=shop',
      ].map((each) => 'variable ${jsonEncode(each)}');
      answers[' inspect '] = [(0, '${variables.join('\n')}\naddress 172.18.0.3\naddress \nnetwork shop')];
      final found = docker();
      final settings = await found.settingsOf((await found.find()).single);
      expect(settings.addresses, ['172.18.0.3']);
      expect(settings.password == password, isTrue);
      expect((settings.username, settings.database, settings.port), ('shop', 'shop', 5432));

      answers[' inspect '] = [(0, 'network host')];
      final host = await found.settingsOf(databaseContainer('db'));
      expect(host.addresses, ['127.0.0.1']);
      expect((host.username, host.password, host.database), ('postgres', '', 'postgres'));
    });

    test('MySQL and MariaDB settings come from the variables of either image', () async {
      final [ofUser, ofRoot] = [testSecret(), testSecret()];
      Future<DatabaseSignIn> signInWith(List<String> variables) async {
        answers[' inspect '] = [
          (0, [for (final each in variables) 'variable ${jsonEncode(each)}'].join('\n')),
        ];
        final settings = await docker().settingsOf(databaseContainer('db', kind: DatabaseKind.mysql));
        expect(settings.port, 3306);
        return (username: settings.username, password: settings.password, database: settings.database);
      }

      for (final brand in ['MYSQL', 'MARIADB']) {
        final root = '${brand}_ROOT_PASSWORD=$ofRoot';
        final named = ['${brand}_USER=shop', '${brand}_PASSWORD=$ofUser', '${brand}_DATABASE=orders'];
        expect(await signInWith([root, ...named]) == (username: 'shop', password: ofUser, database: 'orders'), isTrue);
        expect(await signInWith([root]) == (username: 'root', password: ofRoot, database: 'mysql'), isTrue);
      }
    });

    test('SQL Server settings come from its newer or older variable', () async {
      final password = testSecret();
      for (final variable in ['MSSQL_SA_PASSWORD', 'SA_PASSWORD']) {
        answers[' inspect '] = [(0, 'variable ${jsonEncode('$variable=$password')}')];
        final settings = await docker().settingsOf(databaseContainer('db', kind: DatabaseKind.mssql));
        expect((settings.port, settings.username, settings.database), (1433, 'sa', 'master'));
        expect(settings.password == password, isTrue);
      }
    });

    test('a failure never repeats a variable', () async {
      answers[' inspect '] = [(1, 'variable "POSTGRES_PASSWORD=${testSecret()}"\nsomething broke')];
      await expectLater(docker().settingsOf(databaseContainer('db')), fails(DockerTrouble.failed, 'something broke'));
    });

    test('sudo is tried once the user may not use Docker', () async {
      const denied = (1, 'permission denied while trying to connect to the Docker daemon socket');
      answers[' ps '] = [denied, (0, list)];
      expect((await docker().find()).single.name, 'db');
      expect(asked.last, contains('sudo -n'));

      answers[' ps '] = [denied, (1, 'sudo: a password is required')];
      await expectLater(docker().find(), fails(DockerTrouble.notAllowed, ''));
    });

    test('containers of another machine are not offered', () async {
      answers[' context '] = [(0, 'ssh://ops@elsewhere')];
      await expectLater(docker().find(), fails(DockerTrouble.elsewhere, ''));
      answers[' inspect '] = [(0, 'address 172.18.0.3')];
      await expectLater(docker().settingsOf(databaseContainer('db')), fails(DockerTrouble.elsewhere, ''));
      answers[' context '] = [(1, 'not allowed to ask')];
      await expectLater(docker().find(), fails(DockerTrouble.failed, 'not allowed to ask'));
    });

    test('a server without Docker simply has none', () async {
      answers[' ps '] = [(1, '')];
      expect(await docker().find(), isEmpty);
    });
  });

  test('disconnecting everything also gives up a connection that is only starting', () async {
    final beside = Completer<SSHClient?>();
    final started = <FakeConnection>[];
    Future<SSHClient> own(void Function(SSHClient client) opening) async {
      final client = SSHClient(started.last, username: 'ops');
      opening(client);
      return client;
    }

    final late = ServerLink(shared: () => beside.future, own: own);
    final gaveUp = expectLater(late.client(), throwsA(isA<ConnectException>()));
    late.disconnect();
    beside.complete(null);
    await gaveUp;
    expect(started, isEmpty);

    final dialling = Completer<void>();
    final dialled = ServerLink(
      shared: () async => null,
      own: (opening) async {
        await dialling.future;
        started.add(FakeConnection());
        return own(opening);
      },
    );
    final closed = expectLater(dialled.client(), throwsA(isA<ConnectException>()));
    await pumpEventQueue();
    dialled.disconnect();
    dialling.complete();
    await closed;
    expect((started.single.closed, dialled.current), (true, null));
  });

  test('a row takes no more than what is left of the limit', () {
    final output = RunOutput(limits: const RunLimits(bytes: 10))
      ..startTable([for (final name in 'abc'.split('')) (name: name, isNumber: false)])
      ..row([
        for (final cell in ['12345678', 'long', 'more']) utf8.encode(cell),
      ])
      ..row([utf8.encode('late'), null, null]);
    final table = output.tables.single;
    expect((table.rows.length, table.total), (1, 2));
    expect(table.rows.single, ['12345678', 'lo', '']);
    expect([for (var column = 0; column < 3; column++) table.isCut(0, column)], [false, true, true]);
  });

  test('a cell that is cut inside a character uses up the limit', () {
    final output = RunOutput(limits: const RunLimits(bytes: 4))
      ..startTable([for (final name in 'ab'.split('')) (name: name, isNumber: false)])
      ..row([utf8.encode('A\u{1F600}'), utf8.encode('h')]);
    final table = output.tables.single;
    expect(table.rows.single, ['A', '']);
    expect([table.isCut(0, 0), table.isCut(0, 1)], [true, true]);
  });

  test('a run keeps its first error and that it was stopped, whatever came before', () {
    final output = RunOutput(limits: const RunLimits(messages: 2));
    for (var i = 0; i < 3; i++) {
      output.finish('', affected: i);
    }
    for (var i = 0; i < 3; i++) {
      output.message(DatabaseMessage('$i', isError: true));
    }
    output.message(const StatementStopped());
    expect(
      [
        for (final part in output.parts)
          switch (part) {
            CommandDone(:final affected) => affected,
            StatementStopped() => 'stopped',
            DatabaseMessage(:final text) => text,
            ResultTable() => null,
          },
      ],
      [0, 1, '0', 'stopped'],
    );
  });

  test('a database is told by its image, or by the port it opens', () {
    DatabaseKind? kind(String image, [String ports = '']) => DatabaseKind.ofContainer(image: image, ports: ports);
    for (final image in [
      'postgres',
      'postgres:18-alpine',
      'registry.test:5000/team/postgres:17@sha256:00',
      'postgis/postgis',
    ]) {
      expect(kind(image), DatabaseKind.postgres, reason: image);
    }
    for (final image in ['mysql:8.4', 'mariadb', 'lscr.io/linuxserver/mariadb:latest', 'percona/percona-server:8.0']) {
      expect(kind(image), DatabaseKind.mysql, reason: image);
    }
    expect(kind('ghcr.io/shop/data', '3306/tcp, 33060/tcp'), DatabaseKind.mysql);
    for (final image in ['mcr.microsoft.com/mssql/server:2022-latest', 'mcr.microsoft.com/azure-sql-edge']) {
      expect(kind(image), DatabaseKind.mssql, reason: image);
    }
    expect(kind('shop/server:2', '8080/tcp'), isNull);
    expect(kind('shop/server:2', '1433/tcp'), DatabaseKind.mssql);
    expect(kind('ghcr.io/shop/data', '33060/tcp'), isNull);
    expect(kind('ghcr.io/shop/data', '127.0.0.1:15432->5432/tcp'), DatabaseKind.postgres);
    expect(kind('prometheuscommunity/postgres-exporter', '9187/tcp'), isNull);
    expect(kind('nginx', '15432/tcp'), isNull);
  });
}
