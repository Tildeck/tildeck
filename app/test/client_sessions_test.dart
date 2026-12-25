import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/proxy.dart';
import 'package:tildeck/ssh/securecrt_sessions.dart';
import 'package:tildeck/vault/import_file.dart';
import 'package:tildeck/vault/imported_host.dart';
import 'package:tildeck/vault/models.dart';

import 'test_secrets.dart';

List<int> utf16(String text) => [
  0xff,
  0xfe,
  for (final unit in text.codeUnits) ...[unit & 0xff, unit >> 8],
];

void main() {
  final proxyPassword = testSecret();
  const root = r'HKEY_CURRENT_USER\Software\SimonTatham\PuTTY\Sessions';
  final registry = [
    'Windows Registry Editor Version 5.00',
    '',
    '[$root\\Default%20Settings]',
    '"HostName"=""',
    '',
    '[$root\\Web%20server]',
    '"HostName"="deploy@web.example.com"',
    '"PortNumber"=dword:000008ae',
    '"Protocol"="ssh"',
    '"UserName"=""',
    r'"PublicKeyFile"="C:\\Users\\me\\keys\\web.ppk"',
    '"PortForwardings"="L8080=db.internal:80,4R127.0.0.1:2222=localhost:22,D1080=,L1081=D,X9"',
    '"ProxyMethod"=dword:00000002',
    '"ProxyHost"="proxy.example.com"',
    '"ProxyPort"=dword:00000438',
    '"ProxyUsername"="me"',
    '"ProxyPassword"="$proxyPassword"',
    '',
    '[$root\\Old%20switch]',
    '"HostName"="10.0.0.2"',
    '"PortNumber"=dword:00000017',
    '"Protocol"="telnet"',
    '',
    '[$root\\Inside]',
    '"HostName"="inside.example.com"',
    '"ProxyMethod"=dword:00000006',
    '"ProxyHost"="Web server"',
    '"ProxyPort"=dword:00000050',
    '',
    '[$root\\Socks4]',
    '"HostName"="far.example.com"',
    '"ProxyMethod"=dword:00000001',
    '"ProxyHost"="old.example.com"',
    '"ProxyPort"=dword:00000438',
    '',
    '[$root\\Console]',
    '"HostName"="COM3"',
    '"Protocol"="serial"',
    '',
  ].join('\r\n');

  test("PuTTY's exported sessions come with their proxy, jump host and tunnels", () async {
    final found = await readImportFile('putty.reg', utf16(registry));
    final hosts = {for (final h in found.hosts) h.alias: h};
    expect(hosts.keys, ['Web server', 'Old switch', 'Inside', 'Socks4']);
    final web = hosts['Web server']!;
    expect((web.address, web.user, web.port, web.telnet), ('web.example.com', 'deploy', 2222, false));
    expect(web.identityFiles, [r'C:\Users\me\keys\web.ppk']);
    expect((web.proxy?.kind, web.proxy?.host, web.proxy?.port), (ProxyKind.socks5, 'proxy.example.com', 1080));
    expect(web.proxy?.password == proxyPassword, isTrue);
    ImportedForward rule(ForwardKind kind, int port, [String host = '', int to = 0]) =>
        (kind: kind, bindHost: '127.0.0.1', bindPort: port, destHost: host, destPort: to);
    expect(web.forwards, [
      rule(ForwardKind.local, 8080, 'db.internal', 80),
      rule(ForwardKind.remote, 2222, 'localhost', 22),
      rule(ForwardKind.dynamic, 1080),
      rule(ForwardKind.dynamic, 1081),
    ]);
    expect((hosts['Old switch']!.port, hosts['Old switch']!.telnet), (23, true));
    expect(hosts['Inside']!.jumps, ['Web server']);
    expect(found.unusable, [
      (name: 'Web server: X9', issue: ImportIssue.tunnel),
      (name: 'Socks4', issue: ImportIssue.proxyKind),
      (name: 'Console', issue: ImportIssue.sessionKind),
    ]);
  });

  test("a PuTTY session's name is read in UTF-8 or in an older code page", () async {
    Future<String> name(String key) async => (await readImportFile(
      'putty.reg',
      utf8.encode('REGEDIT4\r\n\r\n[$root\\$key]\r\n"HostName"="a"\r\n'),
    )).hosts.single.alias;
    expect(await name('Caf%C3%A9'), 'Café');
    expect(await name('Caf%E9'), 'Café');
  });

  test("SecureCRT's exported sessions come with their folders", () async {
    final found = await readImportFile(
      'SecureCRT.xml',
      utf8.encode('''
<?xml version="1.0" encoding="UTF-8"?>
<VanDyke version="3.0">
  <key name="Sessions">
    <key name="Default"><string name="Hostname"></string><string name="Protocol Name">SSH2</string></key>
    <key name="Production">
      <key name="web &amp; proxy">
        <dword name="[SSH2] Port">2222</dword>
        <string name="Hostname">web.example.com</string>
        <string name="Username">deploy</string>
        <string name="Protocol Name">SSH2</string>
        <string name="Identity Filename V2">C:\\keys\\web::rawkey</string>
        <string name="Firewall Name">Session:Lab/bastion</string>
      </key>
    </key>
    <key name="Lab">
      <key name="bastion"><string name="Hostname">bastion.example.com</string></key>
      <key name="switch">
        <dword name="Port">2023</dword>
        <string name="Hostname">10.0.0.2</string>
        <string name="Protocol Name">Telnet</string>
        <string name="Firewall Name">None</string>
      </key>
      <key name="console"><string name="Hostname"></string><string name="Protocol Name">Serial</string></key>
    </key>
  </key>
</VanDyke>
'''),
    );
    expect(found.hosts.map((h) => (h.alias, h.group, h.address, h.port, h.user, h.telnet)), [
      ('web & proxy', 'Production', 'web.example.com', 2222, 'deploy', false),
      ('bastion', 'Lab', 'bastion.example.com', null, null, false),
      ('switch', 'Lab', '10.0.0.2', 2023, null, true),
    ]);
    expect([...found.hosts.first.identityFiles, ...found.hosts.first.jumps], [r'C:\keys\web', 'bastion']);
    expect(found.unusable, [(name: 'console', issue: ImportIssue.sessionKind)]);
  });

  String secureCrt(String sessions, [String rest = '']) =>
      '<VanDyke version="3.0"><key name="Sessions">$sessions</key>$rest</VanDyke>';

  test('a SecureCRT session goes through the session its path names, not through another of the same name', () {
    String bastion(String folder) =>
        '<key name="$folder"><key name="bastion"><string name="Hostname">$folder.test</string></key></key>';
    String web(String name, String through) =>
        '<key name="$name"><string name="Hostname">$name.test</string>'
        '<string name="Firewall Name">Session:$through</string></key>';
    final found = parseSecureCrt(
      secureCrt('${bastion('Dev')}${bastion('Prod')}${web('web', 'Prod/bastion')}${web('db', 'Gone/bastion')}'),
    );
    final hosts = {for (final host in found.hosts) host.alias: host};
    expect(hosts[hosts['web']!.jumps.single]!.address, 'Prod.test');
    expect(hosts['db']!.jumps, isEmpty);
    expect(found.unusable, [(name: 'db', issue: ImportIssue.proxyKind)]);
  });

  test("SecureCRT's forwarding rules come with the session; passwords and buttons are named as left out", () {
    final found = parseSecureCrt(
      secureCrt(
        '''
<key name="web">
  <string name="Hostname">web.test</string>
  <string name="Password V2">02:00ff</string>
  <array name="Port Forward Table V2">
    <string>intranet|127.0.0.1,3128|1|proxy.test|3128||</string>
    <string>same|8080|0||80||</string>
    <string>socks|7.7.7.7,1080|0|socks,|22||</string>
    <string>broken|x|1|a|b||</string>
  </array>
  <array name="Reverse Forward Table V2"><string>back|2222|1|build.test|22||</string></array>
</key>
<key name="newer">
  <string name="Hostname">newer.test</string>
  <array name="Port Forward Table V3"><string>1|db|5432|1|fd00::5|5432||</string></array>
</key>''',
        '<key name="ButtonBarV5"><array name="Tools"><string>SEND,uptime,up,,,0,1,</string></array>'
            '<array name="Default"/></key>',
      ),
    );
    final [web, newer] = found.hosts;
    ImportedForward rule(ForwardKind kind, int port, [String host = '', int to = 0, String bind = '127.0.0.1']) =>
        (kind: kind, bindHost: bind, bindPort: port, destHost: host, destPort: to);
    expect(web.forwards, [
      rule(ForwardKind.local, 3128, 'proxy.test', 3128),
      rule(ForwardKind.local, 8080, 'localhost', 80),
      rule(ForwardKind.dynamic, 1080, '', 0, '7.7.7.7'),
      rule(ForwardKind.remote, 2222, 'build.test', 22),
    ]);
    expect(newer.forwards, [rule(ForwardKind.local, 5432, 'fd00::5', 5432)]);
    expect(found.unusable, [
      (name: 'web', issue: ImportIssue.passwordLeftOut),
      (name: 'web: broken', issue: ImportIssue.tunnel),
      (name: 'Tools (1)', issue: ImportIssue.buttons),
    ]);
  });
}
