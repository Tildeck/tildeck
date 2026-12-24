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

  test('WinSCP sites with the same name in two folders both come', () async {
    final found = await read('WinSCP.ini', [
      for (final client in ['North', 'South']) ...[
        '[Sessions\\$client/db]',
        'HostName=10.0.0.5',
        'UserName=root',
        'Tunnel=1',
        'TunnelHostName=${client.toLowerCase()}.test',
      ],
    ]);
    expect(
      [for (final host in found.hosts) (host.group, host.jumps.single)],
      [('North', 'north.test:22'), ('South', 'south.test:22')],
    );
  });

  test('in files dropped together each host keeps the jump host of its own file', () async {
    Future<ImportFound> config(String company) => read('config', [
      'Host bastion',
      '  HostName gate.$company.test',
      'Host $company',
      '  ProxyJump bastion',
      'Host $company-admin',
      '  ProxyJump root@bastion:2222',
      'Host shared',
      '  HostName shared.test',
    ]);
    final found = ImportFound.all([await config('work'), await config('home')]);
    final byAlias = {for (final host in found.hosts) host.alias: host};
    expect(byAlias.keys, [
      'bastion',
      'work',
      'work-admin',
      'shared',
      'bastion (2)',
      'home',
      'home-admin',
    ], reason: 'the same server in both files comes once');
    expect(byAlias['bastion (2)']!.address, 'gate.home.test');
    expect((byAlias['work']!.jumps.single, byAlias['home']!.jumps.single), ('bastion', 'bastion (2)'));
    expect(byAlias['home-admin']!.jumps.single, 'root@bastion (2):2222');
    expect(found.unusable, isEmpty);
  });
}
