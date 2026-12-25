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
    expect(
      sshCommand(const SshAddress(host: 'web', port: 22, username: r'$(reboot)')),
      r"ssh '$(reboot)@web'",
      reason: 'a name from an imported file must not run anything when pasted in a shell',
    );
    expect(sshLink(web), 'ssh://deploy@web.example.com');
    expect(sshLink(inner), 'ssh://ops@[2001:db8::1]:2200');
    expect(sshLink(const SshAddress(host: 'web', port: 22, username: 'a b')), 'ssh://a%20b@web');
  });
}
