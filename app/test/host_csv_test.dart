import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/ssh_connector.dart' show ConnectionProtocol;
import 'package:tildeck/vault/host_csv.dart';
import 'package:tildeck/vault/host_import.dart';
import 'package:tildeck/vault/import_file.dart';
import 'package:tildeck/vault/imported_host.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'hosts_support.dart';
import 'test_secrets.dart';

void main() {
  test('CSV fields may be quoted, hold commas, quotes, and line breaks', () {
    expect(parseCsv('a,"b,c","say ""hi""","two\nlines"\r\n\r\nx,y\n'), [
      ['a', 'b,c', 'say "hi"', 'two\nlines'],
      ['x', 'y'],
    ]);
  });

  test("hosts from a CSV with other tools' headers; a row without a host is named", () {
    const text =
        'Label,Groups,Tags,Hostname/IP,Protocol,Port,Username\n'
        'Web,Production,"nginx,eu",web.example.com,ssh,2222,deploy\n'
        'Switch,Network,,10.0.0.2,telnet,,\n'
        'Nothing,,,,,,\n'
        'Web,,,web2.example.com,,,\n';
    expect(looksLikeHostsCsv(text), isTrue);
    expect(looksLikeHostsCsv('Host web\n  HostName w\n'), isFalse);
    final found = parseHostsCsv(text);
    final hosts = found.hosts;
    expect(hosts.map((h) => h.alias), ['Web', 'Switch', 'Web (2)']);
    final web = hosts.first;
    expect(
      (web.address, web.port, web.user, web.group, web.telnet),
      ('web.example.com', 2222, 'deploy', 'Production', false),
    );
    expect(web.tags, ['nginx', 'eu']);
    expect(hosts[1].telnet, isTrue);
    expect(found.unusable, [(name: 'Nothing', issue: ImportIssue.sessionKind)]);
  });

  test('exported hosts are recognised when the file is imported again, with what they take from their group', () async {
    final vault = await newVault([
      const GroupEntry(id: 'g', name: 'Office', username: 'office', port: 2200),
      const HostEntry(id: 'both', name: 'both', host: 'both.test', username: '', group: 'Office'),
      const HostEntry(id: 'port', name: 'port', host: 'port.test', username: 'root', group: 'Office'),
      const HostEntry(id: 'own', name: 'own', host: 'own.test', username: 'root', ownPort: true, group: 'Office'),
      const HostEntry(id: 'plain', name: 'plain', host: 'plain.test', username: 'root'),
    ]);
    final hosts = parseHostsCsv(hostsToCsv(vault)).hosts;
    expect(
      {for (final h in hosts) h.alias: savedHostLike(vault, h, 'local')?.id},
      {for (final h in vault.hosts) h.name: h.id},
    );
    expect(
      {for (final h in hosts) h.alias: (h.port, h.user)},
      {'both': (2200, 'office'), 'port': (2200, 'root'), 'own': (22, 'root'), 'plain': (22, 'root')},
    );
  });

  test('exported hosts read back the same, without secrets', () async {
    final dir = await Directory.systemTemp.createTemp('tildeck-csv');
    addTearDown(() => dir.delete(recursive: true));
    final vault = Vault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/v.json'));
    await vault.load();
    await vault.create(testSecret());
    final password = testSecret();
    await vault.put(
      HostEntry(
        id: 'h1',
        name: 'Web, primary',
        host: 'web.example.com',
        port: 2222,
        username: 'deploy',
        password: password,
        group: 'Production',
        tags: ['nginx', 'eu'],
      ),
    );
    await vault.put(
      const HostEntry(
        id: 'h2',
        name: 'Switch',
        host: '10.0.0.2',
        port: 23,
        username: '',
        protocol: ConnectionProtocol.telnet,
      ),
    );
    final csv = hostsToCsv(vault);
    expect(csv.contains(password), isFalse, reason: 'the password');

    final other = Vault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/o.json'));
    await other.load();
    await other.create(testSecret());
    final found = parseHostsCsv(csv);
    await importFound(
      other,
      found,
      hosts: {for (final h in found.hosts) h.alias},
      keys: {},
      readKeyFile: (_) async => null,
      defaultUser: 'local',
    );
    final byName = {for (final h in other.hosts) h.name: h};
    final web = byName['Web, primary']!;
    expect((web.host, web.port, web.username, web.group), ('web.example.com', 2222, 'deploy', 'Production'));
    expect(web.tags, ['nginx', 'eu']);
    expect(
      (byName['Switch']!.protocol, byName['Switch']!.port, byName['Switch']!.username),
      (ConnectionProtocol.telnet, 23, ''),
    );
  });

  test('a spreadsheet saves with semicolons or tabs, a separator line, and its own encoding', () async {
    for (final separator in [';', '\t']) {
      final text =
          'sep=$separator\r\n${['Name', 'Host', 'Tags'].join(separator)}\r\n${['Web', 'w', 'a|b'].join(separator)}\r\n';
      final found = await readImportFile('hosts.csv', [0xef, 0xbb, 0xbf, ...utf8.encode(text)]);
      expect(found.hosts.single.address, 'w');
      expect(found.hosts.single.tags, ['a', 'b']);
    }
  });

  test('passwords are kept only when asked, and never named in what could not be used', () async {
    final password = testSecret();
    final found = parseHostsCsv('host,password\nweb,$password\n,$password\n');
    expect(found.hasPasswords, isTrue);
    expect(found.unusable.single.name, '#3', reason: 'a row without a name or a host, by its number');
    for (final keep in [false, true]) {
      final vault = await newVault([]);
      await importFound(
        vault,
        found,
        hosts: {'web'},
        keys: {},
        passwords: keep,
        readKeyFile: (_) async => null,
        defaultUser: 'me',
      );
      expect(vault.hosts.single.password == password, keep);
      expect(vault.hosts.single.password == null, !keep);
    }
  });

  test('the template reads back as hosts', () {
    final hosts = parseHostsCsv(hostsCsvTemplate).hosts;
    expect(hosts.map((h) => (h.alias, h.group, h.telnet)), [
      ('Web server', 'Production/Web', false),
      ('Core switch', 'Network', true),
    ]);
  });
}
