import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/quick_target.dart';
import 'package:tildeck/ssh/ssh_command.dart';

(String, int?, String, bool)? parsed(String text) => switch (QuickTarget.parse(text)) {
  null => null,
  final t => (t.host, t.port, t.username, t.telnet),
};

void main() {
  test('an address typed in the search is understood in every common form', () {
    expect(parsed('ssh deploy@web.example.com -p 2222'), ('web.example.com', 2222, 'deploy', false));
    expect(parsed('ssh -p2222 -l deploy web'), ('web', 2222, 'deploy', false));
    expect(parsed('ssh -t web'), ('web', null, '', false));
    expect(parsed('deploy@web.example.com:2200'), ('web.example.com', 2200, 'deploy', false));
    expect(parsed('deploy@web'), ('web', null, 'deploy', false));
    expect(parsed('10.0.0.7'), ('10.0.0.7', null, '', false));
    expect(parsed('[2001:db8::1]:2200'), ('2001:db8::1', 2200, '', false));
    expect(parsed('2001:db8::1'), ('2001:db8::1', null, '', false));
    expect(parsed('telnet switch.example.com'), ('switch.example.com', null, '', true));
    expect(parsed('telnet 10.0.0.2 2023'), ('10.0.0.2', 2023, '', true));
    expect(parsed('ssh://deploy@web.example.com:2200'), ('web.example.com', 2200, 'deploy', false));
    expect(parsed('telnet://10.0.0.2'), ('10.0.0.2', null, '', true));
  });

  test('a search for a saved host is not taken for an address', () {
    for (final text in ['', 'web', 'web server', 'ssh', 'nginx prod', 'ssh web uptime', 'web:99999', 'a..b', '@web']) {
      expect(parsed(text), isNull, reason: text);
    }
    expect(parsed('ssh -o ProxyCommand=x web'), isNull, reason: 'an option that would be silently ignored');
  });

  test('a link that is not readable text is not an address, instead of an error while the app starts', () {
    for (final link in ['ssh://%ff@web.example.com', 'ssh://%C3%28@web', 'telnet://%ff.example.com']) {
      expect(QuickTarget.ofLink(link), isNull, reason: link);
    }
  });

  test('a host is written as an ssh command and as a link', () {
    const web = SshAddress(host: 'web.example.com', port: 22, username: 'deploy');
    const inner = SshAddress(host: '2001:db8::1', port: 2200, username: 'ops');
    expect(sshCommand(web), 'ssh deploy@web.example.com');
    expect(sshCommand(inner, jumps: [web]), 'ssh -p 2200 -J deploy@web.example.com ops@2001:db8::1');
    expect(sshCommand(web, jumps: [inner, web]), contains('-J ops@[2001:db8::1]:2200,deploy@web.example.com'));
    expect(sshLink(web), 'ssh://deploy@web.example.com');
    expect(sshLink(inner), 'ssh://ops@[2001:db8::1]:2200');
    expect(sshLink(const SshAddress(host: 'web', port: 22, username: 'a b')), 'ssh://a%20b@web');
  });

  test('a host is written as an ssh command only when every shell reads it as the same words', () {
    SshAddress at(String host, {String username = 'ops', int port = 22}) =>
        SshAddress(host: host, port: port, username: username);
    expect(sshCommand(at('web', username: r'EXAMPLE\dana')), r'ssh "EXAMPLE\dana@web"');
    expect(
      sshCommand(
        at('web', username: 'dana@corp'),
        jumps: [at('gate', username: 'ops@corp')],
      ),
      'ssh -J ops@corp@gate dana@corp@web',
    );
    expect(sshCommand(at('fe80::1%eth0')), 'ssh ops@fe80::1%eth0');
    expect(sshCommand(at('web', username: '', port: 2200)), 'ssh -p 2200 web');
    const unusual = [
      "x';Write-Output MARKER #",
      r'$(reboot)',
      'a&b',
      'a|b',
      'a\nb',
      'a b',
      'a -b',
      '-oProxyCommand=x',
      '%PATH%',
      'a"b',
      '\u05d0',
      r'\a',
      r'a\',
      r'a\-b',
      r'a\b\c',
    ];
    for (final text in unusual) {
      expect(sshCommand(at('web', username: text)), isNull, reason: text);
      expect(sshCommand(at(text)), isNull, reason: text);
      expect(
        sshCommand(at('web'), jumps: [at('gate', username: text)]),
        isNull,
        reason: text,
      );
      expect(sshCommand(at('web'), jumps: [at(text)]), isNull, reason: text);
    }
    expect(sshCommand(at('')), isNull);
  });

  test('a jump host is not written with what ssh itself changes in one', () {
    const web = SshAddress(host: 'web', port: 22, username: 'ops');
    for (final jump in const [
      SshAddress(host: 'gate', port: 22, username: r'EXAMPLE\dana'),
      SshAddress(host: 'fe80::1%eth0', port: 22, username: 'ops'),
    ]) {
      expect(sshCommand(web, jumps: [jump]), isNull);
    }
  });
}
