import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/proxy.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ui/hosts_page.dart';
import 'package:tildeck/vault/host_settings.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/usage.dart';
import 'package:tildeck/vault/vault.dart';

import 'hosts_support.dart';
import 'test_secrets.dart';

void main() {
  test('the colour scheme of a host is its own, or the nearest group\'s', () async {
    final vault = await newVault(const [
      GroupEntry(id: 'p', name: 'Production', terminalTheme: 'monokai'),
      GroupEntry(id: 'd', name: 'Production/Databases', terminalTheme: 'nord'),
    ]);
    HostEntry host(String group, [String? theme]) =>
        HostEntry(id: 'h', name: 'h', host: 'h.test', username: 'ops', group: group, terminalTheme: theme);
    expect(terminalThemeOf(vault, host('Production')), 'monokai');
    expect(terminalThemeOf(vault, host('Production/Databases')), 'nord');
    expect(terminalThemeOf(vault, host('Production/Databases', 'dracula')), 'dracula');
    expect(terminalThemeOf(vault, host('')), isNull);
    expect(const GroupEntry(id: 'g', name: 'g', terminalTheme: 'nord').hasSettings, isTrue);
  });

  test('the terminal font and its size are the host\'s own, or the nearest group\'s', () async {
    final vault = await newVault(const [
      GroupEntry(id: 'p', name: 'Production', terminalFont: 'FiraCode', terminalFontSize: 18),
      GroupEntry(id: 'd', name: 'Production/Databases', terminalFont: 'UbuntuMono'),
    ]);
    HostEntry host(String group, {String? font, double? size}) => HostEntry(
      id: 'h',
      name: 'h',
      host: 'h.test',
      username: 'ops',
      group: group,
      terminalFont: font,
      terminalFontSize: size,
    );
    (String?, double?) look(HostEntry host) => (terminalFontOf(vault, host), terminalFontSizeOf(vault, host));
    expect(look(host('Production')), ('FiraCode', 18));
    expect(look(host('Production/Databases')), ('UbuntuMono', 18));
    expect(look(host('Production', font: 'DejaVuSansMono', size: 11)), ('DejaVuSansMono', 11));
    expect(look(host('')), (null, null));
    expect(const GroupEntry(id: 'g', name: 'g', terminalFontSize: 9).hasSettings, isTrue);
  });

  test('what an older version saved opens with the usual font, Backspace, and terminal type', () {
    const chosen = HostEntry(
      id: 'h',
      name: 'h',
      host: 'h.test',
      username: 'ops',
      backspaceIsCtrlH: true,
      terminalFont: 'FiraCode',
      terminalFontSize: 18,
    );
    final kept = HostEntry.fromJson('h', chosen.dataJson());
    expect((kept.backspaceIsCtrlH, kept.terminalFont, kept.terminalFontSize), (true, 'FiraCode', 18));
    final older = HostEntry.fromJson(
      'h',
      chosen.dataJson()..removeWhere((key, _) => key.startsWith('terminal_font') || key == 'backspace_is_ctrl_h'),
    );
    expect((older.backspaceIsCtrlH, older.terminalFont, older.terminalFontSize), (null, null, null));
    expect(const PreferencesEntry(autocomplete: false).readsServerHistory, isFalse, reason: 'it was one switch before');
    expect(const PreferencesEntry(autocomplete: false, serverHistory: true).readsServerHistory, isTrue);
    expect(const PreferencesEntry().readsServerHistory, isTrue);
  });

  HostEntry host(String id, {Map<String, Object?> also = const {}}) =>
      HostEntry.fromJson(id, {'name': id, 'host': '$id.example.com', 'username': '', ...also});
  HostEntry inOffice(String id, {Map<String, Object?> also = const {}}) => host(id, also: {'group': 'Office', ...also});

  final groupPassword = testSecret();
  final ownPassword = testSecret();
  final keyText = testSecret();

  Future<Vault> office(List<VaultEntry> hosts) => newVault([
    KeyEntry(id: 'key', name: 'Office key', privateKey: keyText),
    IdentityEntry(id: 'identity', name: 'Office account', username: 'office', keyId: 'key'),
    const ProxyEntry(id: 'proxy', name: 'Office proxy', kind: ProxyKind.http, host: 'proxy.example.com', port: 3128),
    const SnippetEntry(id: 'snippet', name: 'tmux', command: 'tmux'),
    host('jump'),
    const GroupEntry(
      id: 'group',
      name: 'Office',
      identityId: 'identity',
      port: 2200,
      jumpHostId: 'jump',
      proxyId: 'proxy',
      startupSnippetId: 'snippet',
    ),
    ...hosts,
  ]);

  test("a host's own sign-in wins over the identity of its group", () async {
    final vault = await office([
      inOffice('plain'),
      inOffice('named', also: {'username': 'root'}),
      inOffice('own', also: {'username': 'root', 'password': ownPassword}),
    ]);
    SignIn signIn(String id) => SignIn.of(vault, vault.entry<HostEntry>(id)!);
    expect((signIn('plain').username, signIn('plain').keyId), ('office', 'key'));
    expect((signIn('named').username, signIn('named').keyId), ('root', 'key'));
    expect(signIn('own').username, 'root');
    expect(signIn('own').password == ownPassword, isTrue);
    expect(signIn('own').keyId, isNull, reason: 'its own password, not the key of the group');
  });

  test('a group gives a port and a password to the hosts that name none', () async {
    final vault = await newVault([
      GroupEntry(id: 'group', name: 'Office', username: 'ops', password: groupPassword, port: 2200),
      inOffice('plain'),
      inOffice('other', also: {'port': 2222}),
      inOffice('usual', also: {'port': 22, 'own_port': true}),
      inOffice('switch', also: {'port': 23, 'protocol': 'telnet'}),
    ]);
    int port(String id) => portOf(vault, vault.entry<HostEntry>(id)!);
    expect((port('plain'), port('other'), port('usual'), port('switch')), (2200, 2222, 22, 23));
    expect(SignIn.of(vault, vault.entry<HostEntry>('plain')!).password == groupPassword, isTrue);
  });

  test('a group gives how its hosts connect, and a host keeps what it chose itself', () async {
    final vault = await newVault([
      const GroupEntry(
        id: 'group',
        name: 'Office',
        agentForwarding: true,
        allowOldAlgorithms: true,
        mosh: true,
        moshCommand: 'mosh-server new -p 60000',
        terminalType: 'vt100',
        charset: TerminalCharset.cp437,
        backspaceIsCtrlH: true,
      ),
      const GroupEntry(id: 'web', name: 'Office/Web', mosh: false),
      host('jump'),
      inOffice('plain', also: {'agent_forwarding': false, 'charset': 'utf8', 'mosh': false}),
      const HostEntry(
        id: 'own',
        name: 'own',
        host: 'own.example.com',
        username: '',
        group: 'Office',
        agentForwarding: false,
        allowOldAlgorithms: false,
        mosh: false,
        terminalType: 'xterm',
        charset: TerminalCharset.utf8,
        backspaceIsCtrlH: false,
      ),
      inOffice('behind', also: {'jump_host_id': 'jump'}),
      inOffice('switch', also: {'protocol': 'telnet', 'port': 23}),
      host('inner', also: {'group': 'Office/Web'}),
      host('outside'),
    ]);
    SessionSettings session(String id) => SessionSettings.of(vault, vault.entry<HostEntry>(id)!);
    List<Object?> all(SessionSettings s) => [
      s.agentForwarding,
      s.allowOldAlgorithms,
      s.mosh,
      s.moshCommand,
      s.terminalType,
      s.charset,
      s.backspaceIsCtrlH,
    ];
    const command = 'mosh-server new -p 60000';
    expect(all(session('plain')), [true, true, true, command, 'vt100', TerminalCharset.cp437, true]);
    expect(all(session('own')), [false, false, false, command, 'xterm', TerminalCharset.utf8, false]);
    expect(all(session('outside')), [false, false, false, null, defaultTerminalType, TerminalCharset.utf8, false]);
    expect((session('behind').mosh, session('behind').agentForwarding), (false, true), reason: 'Mosh cannot jump');
    expect(
      (session('switch').mosh, session('switch').agentForwarding, session('switch').backspaceIsCtrlH),
      (false, false, true),
    );
    expect((session('inner').mosh, session('inner').allowOldAlgorithms), (false, true));

    final stored = vault.entry<HostEntry>('own')!.dataJson();
    expect(all(SessionSettings.of(vault, HostEntry.fromJson('own', stored))), all(session('own')));
    expect((stored['mosh'], stored['charset']), (false, 'utf8'), reason: 'what an older version understands');
  });

  test('an older version that changes a host keeps what the host takes from its group and what it refuses', () async {
    Map<String, Object?> savedByOlderVersion(HostEntry host, [Map<String, Object?> changed = const {}]) => {
      ...{...host.dataJson()}..removeWhere((_, value) => value == null),
      ...changed,
    };
    HostEntry refusing({required bool? mosh}) => HostEntry(
      id: 'h',
      name: 'h',
      host: 'h.example.com',
      username: '',
      agentForwarding: false,
      charset: TerminalCharset.utf8,
      mosh: mosh,
    );
    List<Object?> own(Map<String, Object?> stored) {
      final host = HostEntry.fromJson('h', stored);
      return [host.agentForwarding, host.allowOldAlgorithms, host.mosh, host.charset, host.backspaceIsCtrlH];
    }

    final stored = savedByOlderVersion(refusing(mosh: null), {'os': 'debian'});
    for (final setting in ['agent_forwarding', 'allow_old_algorithms', 'mosh', 'backspace_is_ctrl_h']) {
      expect(stored[setting], isFalse, reason: 'an older version reads and writes $setting as a plain switch');
    }
    expect(stored['charset'], 'utf8');
    expect(own(stored), [false, null, null, TerminalCharset.utf8, null]);
    expect(own(savedByOlderVersion(refusing(mosh: null), {'mosh': true})), [
      false,
      null,
      true,
      TerminalCharset.utf8,
      null,
    ]);
    expect(own(savedByOlderVersion(refusing(mosh: true), {'mosh': false, 'charset': 'cp437'})), [
      false,
      null,
      false,
      TerminalCharset.utf8,
      null,
    ]);
  });

  test('a group signs its Telnet hosts in with its Telnet sign-in, never with the one of SSH', () async {
    final telnetPassword = testSecret();
    final vault = await newVault([
      GroupEntry(
        id: 'group',
        name: 'Office',
        username: 'ops',
        password: groupPassword,
        port: 2200,
        telnetUsername: 'admin',
        telnetPassword: telnetPassword,
        telnetPort: 2023,
      ),
      GroupEntry(id: 'other', name: 'Other', username: 'ops', password: groupPassword),
      inOffice('switch', also: {'port': 23, 'protocol': 'telnet'}),
      inOffice(
        'own',
        also: {'port': 23, 'own_port': true, 'protocol': 'telnet', 'username': 'root', 'password': ownPassword},
      ),
      inOffice(
        'both',
        also: {
          'telnet': {'port': 23, 'username': '', 'password': null},
          'identity_id': 'x',
        },
      ),
      host('elsewhere', also: {'group': 'Other', 'port': 23, 'protocol': 'telnet'}),
    ]);
    (String, int, bool) signIn(HostEntry host) {
      final signIn = SignIn.of(vault, host), address = withInheritedAddress(vault, host);
      expect(address.username, signIn.username);
      return (signIn.username, address.port, signIn.password == telnetPassword);
    }

    HostEntry saved(String id) => vault.entry<HostEntry>(id)!;
    expect(signIn(saved('switch')), ('admin', 2023, true));
    expect(signIn(saved('both').overTelnet), ('admin', 2023, true));
    expect(signIn(saved('own')), ('root', 23, false));
    expect(SignIn.of(vault, saved('own')).password == ownPassword, isTrue);
    expect(signIn(saved('elsewhere')), ('', 23, false));
    expect(SignIn.of(vault, saved('elsewhere')).password, isNull);
    expect(portOf(vault, saved('both')), 2200, reason: 'over SSH it keeps the port of SSH');
  });

  test('a host can refuse the jump host, proxy and snippet of its group; an old entry takes them', () async {
    final vault = await office([
      inOffice('old', also: {'jump_host_id': null, 'proxy_id': null, 'startup_snippet_id': null}),
      inOffice('none', also: {'no_jump_host': true, 'no_proxy': true, 'no_startup_snippet': true}),
    ]);
    final old = vault.entry<HostEntry>('old')!;
    final none = vault.entry<HostEntry>('none')!;
    expect(jumpChainOf(vault, old).map((h) => h.id), ['jump']);
    expect(ProxyChoice.of(vault, old).proxy?.id, 'proxy');
    expect(startupSnippetIdOf(vault, old), 'snippet');
    expect(jumpChainOf(vault, none), isEmpty);
    expect(ProxyChoice.of(vault, none).proxy, isNull);
    expect(startupSnippetIdOf(vault, none), isNull);
  });

  test('jump hosts are reached in the order of the list, and an older single one still works', () async {
    final vault = await newVault([
      host('a'),
      host('b'),
      host('c', also: {'jump_host_id': 'a'}),
      host(
        'several',
        also: {
          'earlier_jump_host_ids': ['a', 'b'],
          'jump_host_id': 'c',
        },
      ),
      host('older', also: {'jump_host_id': 'c'}),
      host('loop1', also: {'jump_host_id': 'loop2'}),
      host('loop2', also: {'jump_host_id': 'loop1'}),
      host(
        'missing',
        also: {
          'earlier_jump_host_ids': ['deleted'],
          'jump_host_id': 'a',
        },
      ),
    ]);
    JumpRoute route(String id) => JumpRoute.of(vault, vault.entry<HostEntry>(id)!);
    expect(route('several').nearestFirst.map((h) => h.id), ['c', 'b', 'a']);
    expect(route('older').nearestFirst.map((h) => h.id), ['c', 'a']);
    expect(route('loop1').nearestFirst.map((h) => h.id), ['loop2']);
    expect(route('missing').brokenAt?.id, 'missing');
  });

  test('a version that knows one jump host reads the one next to the host', () {
    final several = HostEntry.fromJson('h', {
      'name': 'h',
      'host': 'h',
      'username': '',
    }).copyWith(jumpHostIds: ['first', 'last']);
    expect(several.dataJson()['jump_host_id'], 'last');
    expect(HostEntry.fromJson('h', several.dataJson().cast()).jumpHostIds, ['first', 'last']);
  });

  Future<BuildContext> context(WidgetTester tester) async {
    late BuildContext found;
    await tester.pumpWidget(
      localized(
        Builder(
          builder: (context) {
            found = context;
            return const SizedBox();
          },
        ),
      ),
    );
    return found;
  }

  testWidgets('a deleted jump host, proxy or key stops the connection instead of connecting without it', (
    tester,
  ) async {
    final withPassword = {'username': 'root', 'password': ownPassword};
    final vault = await tester.vaultWith([
      host('jump', also: {...withPassword, 'proxy_id': 'deleted'}),
      host('noJump', also: {...withPassword, 'jump_host_id': 'deleted'}),
      host('noProxy', also: {...withPassword, 'proxy_id': 'deleted'}),
      host('noKey', also: {'username': 'root', 'auth': 'key', 'key_id': 'deleted'}),
      host('behind', also: {...withPassword, 'jump_host_id': 'jump'}),
    ]);
    for (final (id, says) in [('noJump', 'jump host'), ('noProxy', 'proxy'), ('noKey', 'key'), ('behind', 'proxy')]) {
      final page = await context(tester);
      ConnectionTarget? target;
      var answered = false;
      connectionTargetFor(page, vault, vault.entry<HostEntry>(id)!).then((t) {
        target = t;
        answered = true;
      });
      await tester.pumpAndSettle();
      expect(byKey('brokenReference'), findsOneWidget, reason: id);
      expect(find.textContaining(says), findsWidgets, reason: id);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect((answered, target), (true, null), reason: id);
    }
  });

  testWidgets('a host with SSH and Telnet connects with either one, each with its own sign-in', (tester) async {
    final telnetPassword = testSecret();
    final vault = await tester.vaultWith([
      HostEntry(
        id: 'switch',
        name: 'Switch',
        host: 'switch.example.com',
        port: 2222,
        username: 'root',
        password: ownPassword,
        telnet: TelnetAccess(port: 2023, username: 'admin', password: telnetPassword),
        opensWithTelnet: true,
      ),
    ]);
    final both = vault.entry<HostEntry>('switch')!;
    final page = await context(tester);
    final usual = (await connectionTargetFor(page, vault, both))!;
    expect((usual.protocol, usual.port, usual.username), (ConnectionProtocol.telnet, 2023, 'admin'));
    expect(usual.password == telnetPassword, isTrue);
    if (!page.mounted) return;
    final ssh = (await connectionTargetFor(page, vault, both, protocol: ConnectionProtocol.ssh))!;
    expect((ssh.protocol, ssh.port, ssh.username), (ConnectionProtocol.ssh, 2222, 'root'));
    final stored = both.dataJson();
    expect(
      (stored['protocol'], stored['port'], stored['username']),
      ('ssh', 2222, 'root'),
      reason: 'an older version reads the SSH part',
    );
  });

  testWidgets('a Telnet host connects with the port, sign-in and character set of its group', (tester) async {
    final telnetPassword = testSecret();
    final vault = await tester.vaultWith([
      GroupEntry(
        id: 'group',
        name: 'Office',
        telnetUsername: 'admin',
        telnetPassword: telnetPassword,
        telnetPort: 2023,
        charset: TerminalCharset.cp437,
      ),
      inOffice('switch', also: {'port': 23, 'protocol': 'telnet'}),
    ]);
    final page = await context(tester);
    final target = (await connectionTargetFor(page, vault, vault.entry<HostEntry>('switch')!))!;
    expect(
      (target.protocol, target.port, target.username, target.charset),
      (ConnectionProtocol.telnet, 2023, 'admin', TerminalCharset.cp437),
    );
    expect(target.password == telnetPassword, isTrue);
  });

  test('whatever uses an entry is named before it is deleted', () async {
    final vault = await office([
      inOffice(
        'web',
        also: {
          'earlier_jump_host_ids': ['jump'],
          'jump_host_id': 'other',
        },
      ),
      host('other'),
      const PortForwardEntry(id: 'rule', name: 'Database', hostId: 'jump', bindPort: 5432, destPort: 5432),
    ]);
    final ofJump = EntryUsers.of(vault, {'jump'});
    expect(
      [ofJump.hosts, ofJump.groups, ofJump.forwards],
      [
        ['web'],
        ['Office'],
        ['Database'],
      ],
    );
    final ofProxy = EntryUsers.of(vault, {'proxy'});
    expect(
      [ofProxy.hosts, ofProxy.groups],
      [
        isEmpty,
        ['Office'],
      ],
    );
    expect(EntryUsers.of(vault, {'other', 'web'}).isEmpty, isTrue, reason: 'what is deleted together does not count');
  });
}
