import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/ssh_connector.dart' show ConnectionProtocol;
import 'package:tildeck/vault/ansible_export.dart';
import 'package:tildeck/vault/import_file.dart';
import 'package:tildeck/vault/imported_host.dart';
import 'package:tildeck/vault/models.dart';

import 'hosts_support.dart';
import 'test_secrets.dart';

const ini = r'''
# the whole estate
mail.example.com ansible_port=2200

[web]
web[01:03].example.com ansible_user=deploy   # numbered
www ansible_host=203.0.113.5 ansible_ssh_private_key_file=~/.ssh/web

[db]
db-[a:c]:2222
www

[cache]
[2001:db8::1]:2022

[production:children]
web
db

[production:vars]
ansible_user=ops
ansible_ssh_common_args='-o StrictHostKeyChecking=no -o ProxyJump="jump@bastion:2222,inner"'

[web:vars]
ansible_port=22022

[local]
here ansible_connection=local
win ansible_connection=winrm
''';

const yaml = r'''
all:
  vars:
    ansible_user: root
  hosts:
    lonely:
  children:
    europe:
      children:
        paris:
          hosts:
            par[1:2]:
              ansible_port: 2201
            secret:
              ansible_host: 203.0.113.7
              ansible_password: !vault |
                $ANSIBLE_VAULT;1.1;AES256
                3438303133
            template:
              ansible_host: "{{ address }}"
          vars:
            ansible_ssh_common_args: -o ProxyCommand="ssh -W %h:%p -q ops@gate"
    blue:
      hosts:
        par1:
''';

void main() {
  Future<ImportFound> read(String name, String text) => readImportFile(name, utf8.encode(text));
  Map<String, ImportedHost> byName(ImportFound found) => {for (final h in found.hosts) h.alias: h};

  test('an INI inventory: ranges, ports, groups in groups, variables of groups, and jump hosts', () async {
    final found = await read('hosts', ini);
    final hosts = byName(found);
    expect(hosts.keys, [
      'mail.example.com',
      'web01.example.com',
      'web02.example.com',
      'web03.example.com',
      'www',
      'db-a',
      'db-b',
      'db-c',
      '2001:db8::1',
    ]);
    expect((hosts['mail.example.com']!.port, hosts['mail.example.com']!.group), (2200, ''));
    final web = hosts['web02.example.com']!;
    expect(
      (web.user, web.port, web.group),
      ('deploy', 22022, 'production/web'),
      reason: 'the host and nearer groups win',
    );
    expect(web.jumps, ['jump@bastion:2222', 'inner']);
    final www = hosts['www']!;
    expect((www.hostName, www.user, www.group), ('203.0.113.5', 'ops', 'production/web'));
    expect(www.identityFiles, ['~/.ssh/web']);
    expect(www.tags, ['db'], reason: 'its second group');
    expect(hosts['db-b']!.port, 2222);
    expect((hosts['2001:db8::1']!.port, hosts['2001:db8::1']!.group), (2022, 'cache'));
    expect(found.unusable, [
      (name: 'here (local)', issue: ImportIssue.ansibleConnection),
      (name: 'win (winrm)', issue: ImportIssue.ansibleConnection),
    ]);
  });

  test('a YAML inventory: encrypted and computed values are reported, not guessed', () async {
    final found = await read('inventory.yml', yaml);
    final hosts = byName(found);
    expect(hosts.keys, ['lonely', 'par1', 'par2', 'secret', 'template']);
    expect((hosts['lonely']!.group, hosts['lonely']!.user), ('', 'root'));
    expect((hosts['par1']!.group, hosts['par1']!.port), ('europe/paris', 2201));
    expect(hosts['par1']!.tags, ['blue']);
    expect(hosts['par1']!.jumps, ['ops@gate']);
    expect(hosts['secret']!.password, isNull);
    expect(hosts['template']!.address, 'template');
    expect(found.unusable, [
      (name: 'ansible_password: secret', issue: ImportIssue.ansibleVault),
      (name: 'ansible_host: template', issue: ImportIssue.ansibleTemplate),
    ]);
  });

  test('a file that is encrypted as a whole says so', () async {
    final found = await read('hosts.yml', '\$ANSIBLE_VAULT;1.1;AES256\n3438\n');
    expect(found.unusable.single.issue, ImportIssue.ansibleVault);
  });

  test('other files are not taken for an inventory', () async {
    expect((await read('config', 'Host [a]\n  HostName x\n')).hosts.single.hostName, 'x');
    expect((await read('site.yml', '- hosts: all\n  roles: [x]\n')).hosts, isEmpty);
    expect((await read('compose.yml', 'services:\n  web:\n    image: x\n')).hosts, isEmpty);
  });

  test('the hosts leave as an inventory that comes back the same, without passwords', () async {
    final password = testSecret();
    final vault = await newVault([
      const GroupEntry(id: 'g', name: 'Production', username: 'ops', port: 2200),
      const HostEntry(id: 'j', name: 'Jump box', host: '203.0.113.1', port: 2222, username: 'jump'),
      HostEntry(
        id: 'w',
        name: 'web',
        group: 'Production/Web servers',
        host: '10.0.0.5',
        username: '',
        password: password,
        tags: const ['eu-west', 'nginx'],
        jumpHostId: 'j',
      ),
      const HostEntry(id: 't', name: 'switch', host: '10.0.0.9', username: '', protocol: ConnectionProtocol.telnet),
    ]);
    final text = hostsToAnsibleInventory(vault);
    expect(text.contains(password), isFalse);
    expect(text, contains('[Production:children]\nWeb_servers\n'));
    final hosts = byName(await read('tildeck-hosts.ini', text));
    expect(hosts.keys, ['Jump-box', 'web']);
    final web = hosts['web']!;
    expect((web.address, web.port, web.user, web.group), ('10.0.0.5', 2200, 'ops', 'Production/Web_servers'));
    expect(web.jumps, ['jump@203.0.113.1:2222']);
    expect(web.tags, ['eu_west', 'nginx']);
  });
}
