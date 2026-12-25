import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/ssh_config.dart';
import 'package:tildeck/vault/imported_host.dart';
import 'package:tildeck/vault/models.dart';

const config = '''
# Work
Host bastion
    HostName bastion.example.com
    User jump
    Port 2222

Host web-01 web-02
  HostName %h.internal
  ProxyJump bastion
  IdentityFile ~/.ssh/id_ed25519

Host db
  HostName=db.internal
  User "postgres admin"
  ProxyJump jump@bastion:2222,other

Match host *.internal
  User ignored

Host *.example.com !secret.example.com
  User example

Host *
  User me
  IdentityFile ~/.ssh/id_rsa
  Port 22
''';

void main() {
  Future<Map<String, ImportedHost>> read(String text, [Map<String, List<String>> files = const {}]) async => {
    for (final h in (await readSshConfig(text, included: (path) async => files[path])).hosts) h.alias: h,
  };

  test('named hosts, with the first value of each option across matching blocks', () async {
    final hosts = await read(config);
    expect(hosts.keys, ['bastion', 'web-01', 'web-02', 'db'], reason: 'wildcards and negations name no host');

    final bastion = hosts['bastion']!;
    expect((bastion.address, bastion.user, bastion.port), ('bastion.example.com', 'jump', 2222));
    expect(bastion.identityFiles, ['~/.ssh/id_rsa'], reason: 'from Host *');

    final web = hosts['web-02']!;
    expect((web.user, web.port, web.jumps.single), ('me', 22, 'bastion'));
    expect(web.identityFiles, ['~/.ssh/id_ed25519', '~/.ssh/id_rsa'], reason: 'identity files add up, in order');

    final db = hosts['db']!;
    expect((db.address, db.user), ('db.internal', 'postgres admin'), reason: '= and quotes; Match is not followed');
    expect(db.jumps, ['jump@bastion:2222', 'other']);
  });

  test('agent forwarding is read, and a host without a key file takes the default one', () async {
    final found = await readSshConfig('''
Host a
  ForwardAgent yes
Host b
  IdentityFile none
Host c
  IdentityFile ~/.ssh/c
  ForwardAgent no
''', defaultKeyFile: '~/.ssh/id_rsa');
    expect(
      [for (final h in found.hosts) (h.alias, h.agentForwarding, h.identityFiles.join())],
      [('a', true, '~/.ssh/id_rsa'), ('b', null, ''), ('c', false, '~/.ssh/c')],
    );
  });

  test('ProxyJump none means none, and ssh -W is a jump host', () async {
    final found = await readSshConfig('''
Host a
  ProxyJump none
Host b
  ProxyCommand ssh -q -W %h:%p me@bastion
Host c
  ProxyCommand nc -X 5 -x proxy:1080 %h %p
''');
    expect(found.hosts.map((h) => h.jumps), [
      <String>[],
      ['me@bastion'],
      <String>[],
    ]);
    expect(found.hosts.first.address, 'a');
    expect(found.unusable, [(name: 'c', issue: ImportIssue.proxyKind)], reason: 'it would not be reached directly');
  });

  test('included files are read where they are named, as ssh does', () async {
    final hosts = await read(
      '''
Include config.d/*
Host web
  Include web.conf
  Port 2200
Host *
  User me
''',
      {
        'config.d/*': ['Host work\n  HostName work.example.com\n', 'Host home\n  User shlomi\n'],
        'web.conf': ['HostName web.example.com\nHost other\n  HostName never.example.com\n'],
      },
    );
    expect(hosts.keys, ['work', 'home', 'web'], reason: 'a file included under web speaks only of web');
    expect((hosts['work']!.address, hosts['work']!.user), ('work.example.com', 'me'));
    expect(hosts['home']!.user, 'shlomi');
    expect((hosts['web']!.address, hosts['web']!.port), ('web.example.com', 2200));
  });

  test('a missing included file is named, and one that includes itself ends', () async {
    final found = await readSshConfig('Include missing.conf\nHost a\n');
    expect(found.unusable, [(name: 'missing.conf', issue: ImportIssue.includeMissing)]);
    final looping = await read('Include self\nHost a\n', {
      'self': ['Include self\nHost b\n'],
    });
    expect(looping.keys, containsAll(['a', 'b']));
  });

  test('port forwardings become rules', () async {
    final hosts = await read('''
Host db
  LocalForward 5432 localhost:5432
  LocalForward 0.0.0.0:8080 [::1]:80
  RemoteForward 9000 localhost:3000
  DynamicForward 1080
''');
    expect(hosts['db']!.forwards, [
      (kind: ForwardKind.local, bindHost: '127.0.0.1', bindPort: 5432, destHost: 'localhost', destPort: 5432),
      (kind: ForwardKind.local, bindHost: '0.0.0.0', bindPort: 8080, destHost: '::1', destPort: 80),
      (kind: ForwardKind.remote, bindHost: '127.0.0.1', bindPort: 9000, destHost: 'localhost', destPort: 3000),
      (kind: ForwardKind.dynamic, bindHost: '127.0.0.1', bindPort: 1080, destHost: '', destPort: 0),
    ]);
  });
  test('a pattern with many stars is matched at once', () {
    final name = 'a' * 60;
    final watch = Stopwatch()..start();
    expect(matchesGlob('${'*a' * 30}*b', name), isFalse);
    expect(matchesGlob('${'*a' * 30}*', name), isTrue);
    expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
    for (final (pattern, text, matches) in [
      ('*', '', true),
      ('', 'a', false),
      ('web-*.example.com', 'WEB-01.example.com', true),
      ('web-*.example.com', 'web-01.example.org', false),
      ('web-??', 'web-01', true),
      ('web-??', 'web-1', false),
      ('*.a.b', 'x.a.a.b', true),
      ('10.0.0.1', '10a0b0c1', false),
    ]) {
      expect(matchesGlob(pattern, text), matches, reason: '$pattern on $text');
    }
  });
}
