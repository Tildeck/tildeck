import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/proxy.dart';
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
      r'[Sessions\closed]',
      'HostName=closed.example.com',
      'AgentFwd=0',
      r'[Sessions\plain]',
      'HostName=plain.example.com',
      r'[Sessions\ftp]',
      'HostName=ftp.example.com',
      'FSProtocol=5',
    ]);
    final host = found.hosts.first;
    expect(
      (host.alias, host.address, host.port, host.user, host.group),
      ('My server', 'web.example.com', 2222, 'deploy', 'Work'),
    );
    expect(host.identityFiles, [r'C:\Keys\my key.ppk']);
    expect((host.jumps.single, host.jumpKeyFile), ('jump@gate.example.com:22', r'C:\Keys\gate.ppk'));
    expect([for (final host in found.hosts) host.agentForwarding], [true, false, null]);
    expect(host.password, isNull);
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

  test('MTPuTTY servers come with their folder and key, from its own file and from an exported list', () async {
    const servers = [
      '<Servers><Putty>',
      '  <Node Type="0"><DisplayName>Lab/Core</DisplayName>',
      '    <Node Type="1"><SavedSession>Default Settings</SavedSession><DisplayName>vEX1</DisplayName>',
      '      <ServerName>10.0.1.1</ServerName><PuttyConType>4</PuttyConType><Port>2222</Port>',
      '      <UserName>admin</UserName><Password>left-out</Password></Node>',
      '    <Node Type="1"><SavedSession>desert</SavedSession><DisplayName>saved only</DisplayName>',
      '      <ServerName></ServerName><PuttyConType>4</PuttyConType><CLParams>-load desert</CLParams></Node>',
      '  </Node>',
      '  <Node Type="1"><DisplayName>switch</DisplayName><ServerName>10.0.1.2</ServerName>',
      '    <PuttyConType>2</PuttyConType><Port>23</Port></Node>',
      '  <Node Type="1"><DisplayName>console</DisplayName><ServerName>COM3</ServerName>',
      '    <PuttyConType>5</PuttyConType></Node>',
      '  <Node Type="1"><DisplayName>keybox</DisplayName><ServerName>10.0.3.3</ServerName>',
      r'    <CLParams>10.0.3.3 -ssh -P 2200 -l netops -i &quot;C:\my keys\lab.ppk&quot;</CLParams></Node>',
      '</Putty></Servers>',
    ];
    for (final lines in [
      servers,
      ['<MTPutty version="1.0"><Globals></Globals>', ...servers, '</MTPutty>'],
    ]) {
      final found = await read('mtputty.xml', ['<?xml version="1.0" encoding="UTF-8"?>', ...lines]);
      expect(
        [for (final host in found.hosts) (host.alias, host.address, host.port, host.user, host.group, host.telnet)],
        [
          ('vEX1', '10.0.1.1', 2222, 'admin', 'Lab-Core', false),
          ('switch', '10.0.1.2', 23, null, '', true),
          ('keybox', '10.0.3.3', 2200, 'netops', '', false),
        ],
      );
      expect(found.hosts.last.identityFiles, [r'C:\my keys\lab.ppk']);
      expect(found.unusable, [
        (name: 'vEX1', issue: ImportIssue.passwordLeftOut),
        (name: 'saved only', issue: ImportIssue.inPuttySession),
        (name: 'console', issue: ImportIssue.sessionKind),
      ]);
    }
  });

  test('an MTPuTTY server whose port and kind are left at 0 has the usual ones', () async {
    final found = await read('servers.xml', [
      '<Servers><Putty>',
      for (final (name, arguments) in [('web', '-ssh'), ('switch', '-telnet'), ('odd', '-ssh -P 2200')])
        '<Node Type="1"><DisplayName>$name</DisplayName><ServerName>$name.test</ServerName>'
            '<PuttyConType>0</PuttyConType><Port>0</Port><CLParams>$name.test $arguments</CLParams></Node>',
      '</Putty></Servers>',
    ]);
    expect(
      [for (final host in found.hosts) (host.alias, host.port, host.telnet)],
      [('web', null, false), ('switch', null, true), ('odd', 2200, false)],
    );
    expect(found.unusable, isEmpty);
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

  test('of files dropped together only a host with the same connection settings is a repeat', () async {
    ImportFound file({
      List<String> jumps = const [],
      String? jumpKeyFile,
      ProxyConfig? proxy,
      int? port,
      bool telnet = false,
      String gate = 'gate.test',
      List<String> keyFiles = const [],
      List<String> gateKeyFiles = const [],
    }) => ImportFound(
      hosts: [
        ImportedHost(
          alias: 'db',
          hostName: 'db.test',
          user: 'ops',
          port: port,
          jumps: jumps,
          jumpKeyFile: jumpKeyFile,
          proxy: proxy,
          telnet: telnet,
          identityFiles: keyFiles,
        ),
        ImportedHost(alias: 'gate', hostName: gate, identityFiles: gateKeyFiles),
      ],
      unusable: [(name: 'db', issue: ImportIssue.passwordLeftOut)],
    );
    const proxy = ProxyConfig(kind: ProxyKind.socks5, host: 'proxy.test', port: 1080);
    final others = {
      'a jump host': file(jumps: ['north.test']),
      'another jump host': file(jumps: ['south.test']),
      'the key of a jump host': file(jumps: ['north.test'], jumpKeyFile: 'north.pem'),
      'a proxy': file(proxy: proxy),
      'a jump host of the file': file(jumps: ['gate']),
      'a jump host with the same name at another address': file(jumps: ['gate'], gate: 'other.test'),
      'another protocol on the same port': file(telnet: true, port: 22),
      'a key file': file(keyFiles: ['north.pem']),
      'another key file': file(keyFiles: ['south.pem']),
      'a jump host with the same address and its own key file': file(jumps: ['gate'], gateKeyFiles: ['north.pem']),
    };
    final found = ImportFound.all([file(), file(port: 22), ...others.values, ...others.values]);
    final db = [
      for (final host in found.hosts)
        if (host.address == 'db.test') host,
    ];
    expect(
      [for (final host in db) (host.alias, host.jumps.join(), host.proxy?.host, host.telnet)],
      [
        ('db', '', null, false),
        ('db (2)', 'north.test', null, false),
        ('db (3)', 'south.test', null, false),
        ('db (4)', 'north.test', null, false),
        ('db (5)', '', 'proxy.test', false),
        ('db (6)', 'gate', null, false),
        ('db (7)', 'gate (2)', null, false),
        ('db (8)', '', null, true),
        ('db (9)', '', null, false),
        ('db (10)', '', null, false),
        ('db (11)', 'gate (3)', null, false),
      ],
    );
    expect(found.unusable.map((left) => left.name), db.map((host) => host.alias));
  });

  test('hosts that jump through each other are repeats in a second file too', () async {
    Future<ImportFound> config() => read('config', ['Host a', '  ProxyJump b', 'Host b', '  ProxyJump a']);
    final found = ImportFound.all([await config(), await config()]);
    expect(found.hosts.map((host) => host.alias), ['a', 'b']);
  });

  test('sessions of two programs are repeats only when they connect in the same way', () async {
    List<String> program(String name, String gate) => [
      for (final MapEntry(key: session, value: settings) in {
        'gate': ['"HostName"="$gate"'],
        'db': [
          '"HostName"="db.test"',
          '"ProxyMethod"=dword:00000006',
          '"ProxyHost"="gate"',
          '"ProxyPort"=dword:00000016',
        ],
        'switch': ['"HostName"="switch.test"', '"PortNumber"=dword:00000017', '"Protocol"="telnet"'],
        'far': [
          '"HostName"="far.test"',
          '"ProxyMethod"=dword:00000002',
          '"ProxyHost"="proxy.$gate"',
          '"ProxyPort"=dword:00000438',
        ],
      }.entries) ...['[HKEY_CURRENT_USER\\Software\\$name\\Sessions\\$session]', ...settings, ''],
    ];
    final found = await read('sessions.reg', [
      'Windows Registry Editor Version 5.00',
      '',
      ...program(r'SimonTatham\PuTTY', 'north.test'),
      ...program(r'9bis.com\KiTTY', 'south.test'),
    ]);
    expect(
      [for (final host in found.hosts) (host.alias, host.jumps.firstOrNull ?? host.proxy?.host)],
      [
        ('gate', null),
        ('db', 'gate'),
        ('switch', null),
        ('far', 'proxy.north.test'),
        ('gate (2)', null),
        ('db (2)', 'gate (2)'),
        ('far (2)', 'proxy.south.test'),
      ],
    );
  });
}
