import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/vault/import_file.dart';
import 'package:tildeck/vault/imported_host.dart';

void main() {
  Future<ImportFound> read(String name, List<String> lines) => readImportFile(name, utf8.encode(lines.join('\r\n')));

  test('WinSCP sites come with their folder, key and tunnel, and without their password', () async {
    final found = await read('WinSCP.ini', [
      '[Configuration]',
      'RandomSeedFile=%25APPDATA%25%5Cwinscp.rnd',
      r'[Sessions\Default%20Settings]',
      'UserName=nobody',
      r'[Sessions\Work/My%20server]',
      'HostName=web.example.com',
      'PortNumber=2222',
      'UserName=deploy',
      'Password=A35C435B9556B1237C2DFE15080F2',
      r'PublicKeyFile=C:%5CKeys%5Cmy%20key.ppk',
      'AgentFwd=1',
      'Tunnel=1',
      'TunnelHostName=gate.example.com',
      'TunnelUserName=jump',
      r'TunnelPublicKeyFile=C:%5CKeys%5Cgate.ppk',
      r'[Sessions\ftp]',
      'HostName=ftp.example.com',
      'FSProtocol=5',
    ]);
    final host = found.hosts.single;
    expect(
      (host.alias, host.address, host.port, host.user, host.group),
      ('My server', 'web.example.com', 2222, 'deploy', 'Work'),
    );
    expect(host.identityFiles, [r'C:\Keys\my key.ppk']);
    expect((host.jumps.single, host.jumpKeyFile), ('jump@gate.example.com:22', r'C:\Keys\gate.ppk'));
    expect((host.agentForwarding, host.password), (true, null));
    expect(found.unusable, [
      (name: 'My server', issue: ImportIssue.passwordLeftOut),
      (name: 'ftp', issue: ImportIssue.sessionKind),
    ]);
  });

  test('KiTTY and WinSCP sessions are read from an exported registry beside those of PuTTY', () async {
    const software = r'HKEY_CURRENT_USER\Software';
    List<String> session(String program, String name, Map<String, String> settings) => [
      '[$software\\$program\\Sessions\\$name]',
      for (final MapEntry(:key, :value) in settings.entries) '"$key"=$value',
      '',
    ];
    const web = {'HostName': '"web.example.com"', 'Protocol': '"ssh"', 'PortNumber': 'dword:00000016'};
    final found = await read('sessions.reg', [
      'Windows Registry Editor Version 5.00',
      '',
      ...session(r'SimonTatham\PuTTY', 'web', web),
      ...session(r'9bis.com\KiTTY', 'web', {...web, 'Folder': '"Work"'}),
      ...session(r'9bis.com\KiTTY', 'db', {
        ...web,
        'HostName': '"db.example.com"',
        'Folder': '"Work"',
        'Password': '"obscured"',
      }),
      ...session(r'Martin Prikryl\WinSCP 2', 'Lab/files', {'HostName': '"files.example.com"', 'UserName': '"me"'}),
    ]);
    expect(
      [for (final host in found.hosts) (host.alias, host.address, host.user, host.group)],
      [
        ('web', 'web.example.com', null, ''),
        ('db', 'db.example.com', null, 'Work'),
        ('files', 'files.example.com', 'me', 'Lab'),
      ],
      reason: 'the same session in two programs comes once',
    );
    expect(found.unusable, [(name: 'db', issue: ImportIssue.passwordLeftOut)]);
  });

  test('SuperPuTTY sessions come with their folder and key, and without a password in their arguments', () async {
    final found = await read('Sessions.XML', [
      '<?xml version="1.0" encoding="utf-8"?>',
      '<ArrayOfSessionData xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">',
      r'  <SessionData SessionId="Work/Web/web 1" SessionName="web 1" Host="10.0.0.1" Port="2222" Proto="SSH" '
          r'Username="root" ExtraArgs="-pw left-out -i &quot;C:\my keys\web.ppk&quot;" />',
      '  <SessionData SessionId="router" SessionName="router" Host="10.0.0.2" Port="23" Proto="Telnet" Username="" />',
      '  <SessionData SessionId="desk" SessionName="desk" Host="10.0.0.3" Port="3389" Proto="RDP" />',
      '</ArrayOfSessionData>',
    ]);
    expect(
      [for (final host in found.hosts) (host.alias, host.address, host.port, host.user, host.group, host.telnet)],
      [('web 1', '10.0.0.1', 2222, 'root', 'Work/Web', false), ('router', '10.0.0.2', 23, null, '', true)],
    );
    expect(found.hosts.first.identityFiles, [r'C:\my keys\web.ppk']);
    expect(found.unusable, [
      (name: 'web 1', issue: ImportIssue.passwordLeftOut),
      (name: 'desk', issue: ImportIssue.sessionKind),
    ]);
  });

  test('files dropped together are read as one, and a name in two of them is named as left out', () {
    final found = ImportFound.all([
      ImportFound(
        hosts: [ImportedHost(alias: 'web', hostName: 'a')],
        keys: const [ImportedKey('id', 'x')],
      ),
      ImportFound(
        hosts: [
          ImportedHost(alias: 'web', hostName: 'b'),
          ImportedHost(alias: 'db'),
        ],
      ),
    ]);
    expect([for (final host in found.hosts) host.address], ['a', 'db']);
    expect(found.keys.single.name, 'id');
    expect(found.unusable, [(name: 'web', issue: ImportIssue.sameName)]);
  });
}
