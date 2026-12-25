import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/argument_values.dart';
import 'package:tildeck/ssh/autocomplete.dart';
import 'package:tildeck/ssh/command_options.dart';
import 'package:tildeck/ssh/path_completion.dart';
import 'package:tildeck/ssh/shell_words.dart';

void main() {
  group('the word being typed', () {
    List<String> parts(String line) => switch (ShellWord.last(line)!) {
      final word => [...word.before, word.text],
    };

    test('is found in its own command', () {
      expect(parts('cat /etc/ho'), ['cat', '/etc/ho']);
      expect(parts('cd /srv && ls sr'), ['ls', 'sr']);
      expect(parts('ps aux | grep ngi'), ['grep', 'ngi']);
      expect(parts('sudo -u www git che'), ['git', 'che']);
      expect(parts('LANG=C ls fo'), ['ls', 'fo']);
      expect(parts('git '), ['git', '']);
    });

    test('is read without its quotes and backslashes', () {
      expect(parts(r'cat my\ fi'), ['cat', 'my fi']);
      expect(parts('cat "my fi'), ['cat', 'my fi']);
      expect(parts("cat 'a;b"), ['cat', 'a;b']);
    });

    test('is not guessed when the shell would expand it', () {
      for (final line in [r'cat $HOME/fi', 'cat *.lo', r'cat "$x/f', 'cat `pwd`/f', 'cat {a,b', r'cat my\']) {
        expect(ShellWord.last(line), isNull, reason: line);
      }
    });

    test('is completed so that the shell reads the name as it is', () {
      const name = r"it's $5; rm";
      String complete(String line) => ShellWord.last(line)!.completedWith(name, isWhole: true);
      expect(complete('cat '), r"cat it\'s\ \$5\;\ rm");
      expect(complete('cat "'), r'''cat "it's \$5; rm"''');
      expect(complete("cat '"), r"cat 'it'\''s $5; rm'");
      expect(ShellWord.last('cat "a')!.completedWith('b!rm c', isWhole: true), r'''cat "ab"\!"rm c"''');
    });
  });

  group('options', () {
    late CommandOptions known;
    setUpAll(() async => known = CommandOptions.parse(await File('assets/commands/commands.json').readAsString()));
    List<String> options(String line) => [for (final o in known.matching(ShellWord.last(line)!)) o.name];

    test('come for the command and its subcommands, without those already typed', () {
      expect(options('git che'), ['checkout', 'cherry-pick']);
      expect(options('sudo systemctl rel'), ['reload', 'reload-or-restart']);
      expect(options('git commit --am'), ['--amend']);
      expect(options('docker compose up --det'), ['--detach']);
      expect(options('docker container ls --al'), ['--all']);
      expect(options('git commit --amend --am'), isEmpty);
      expect(options('git commit -m x --mess'), isEmpty, reason: 'the short name of the same option is there');
      expect(options('echo che'), isEmpty);
      expect(options('git checkout che'), isEmpty);
      expect(options('git > che'), isEmpty);
      expect(options('tar -x'), containsAll(['-xzf', '-xf']));
    });

    test('say in a few words what they do', () {
      String? said(String line) => known.matching(ShellWord.last(line)!).first.description;
      expect(said('git com'), 'Record changes to the repository');
      expect(said('sudo journalctl --foll'), 'Keep showing new entries');
      expect(said('find . -mti'), 'Changed this many days ago');
    });

    test('are named and described in plain text, short enough for one line', () async {
      final strange = RegExp('[^\\x20-\\x7e\\u2026]');
      void check(Object? node) {
        if (node is String) {
          expect(node.length, lessThanOrEqualTo(91), reason: node);
          expect(strange.hasMatch(node), isFalse, reason: node);
        } else if (node is Map<String, dynamic>) {
          node.keys.forEach(check);
          node.values.forEach(check);
        }
      }

      check(jsonDecode(await File('assets/commands/commands.json').readAsString()));
    });
  });

  group('values', () {
    late List<({String command, String input})> asked;
    late String answer;
    late ArgumentValues values;
    setUp(() {
      asked = [];
      values = ArgumentValues(
        run: (command, input) async {
          asked.add((command: command, input: input));
          return 'tildeck-answer\n$answer';
        },
        changed: () {},
      );
    });

    Future<List<String>> suggested(String line, {String? folder = '/srv/app'}) async {
      List<String> now() => [
        for (final s in values.suggest(ShellWord.last(line)!, shellFolder: folder, lineNumber: 0))
          '${s.command} | ${s.description}',
      ];
      now();
      await pumpEventQueue();
      return now();
    }

    test('of git are the branches of the folder of the shell', () async {
      answer =
          'refs/heads/main Release 2.1\n'
          'refs/heads/fix/login Accept long names\n'
          'refs/remotes/origin/HEAD Release 2.1\n'
          'refs/remotes/origin/main Release 2.1\n'
          'refs/remotes/origin/feature/search Search\n';
      expect(await suggested('git checkout '), [
        'git checkout main | Release 2.1',
        'git checkout fix/login | Accept long names',
        'git checkout feature/search | Search',
      ]);
      expect(asked.single.input, '/srv/app\n');
      expect(await suggested('git merge or'), [
        'git merge origin/main | Release 2.1',
        'git merge origin/feature/search | Search',
      ]);
      expect(await suggested('git push origin fi'), ['git push origin fix/login | Accept long names']);
      expect(await suggested('git push '), isEmpty);
      expect(await suggested('git checkout -- ma'), isEmpty);
      expect(await suggested('git switch ma', folder: null), ['git switch main | Release 2.1']);
      expect(asked.last.input, isEmpty, reason: 'found from the shell itself');
    });

    test('of systemctl and journalctl are the units, with their state', () async {
      answer =
          'nginx.service loaded active running A high performance web server\n'
          '\u25cf backup.timer loaded failed failed Nightly backup\n'
          'nginx.service enabled enabled\n'
          'nginx-debug.service disabled enabled\n'
          'getty@.service enabled enabled\n';
      expect(await suggested('sudo systemctl restart ngi'), [
        'sudo systemctl restart nginx | running \u00b7 A high performance web server',
        'sudo systemctl restart nginx-debug | disabled',
      ]);
      expect(await suggested('journalctl -f -u ba'), ['journalctl -f -u backup.timer | failed \u00b7 Nightly backup']);
      expect(await suggested('systemctl get'), isEmpty);
      expect(asked, hasLength(1));
      expect(await suggested('systemctl --user stop ngi'), hasLength(2));
      expect(asked.last.command, contains('systemctl --user list-units'));
    });

    test('of docker are the containers, once each', () async {
      answer = 'web-1 Up 3 days (healthy)\ndb-1 Exited (0) 2 hours ago\n';
      expect(await suggested('docker logs --follow we'), ['docker logs --follow web-1 | Up 3 days (healthy)']);
      expect(await suggested('docker container stop '), hasLength(2));
      expect(await suggested('docker rm web-1 '), ['docker rm web-1 db-1 | Exited (0) 2 hours ago']);
      expect(await suggested('docker exec web-1 d'), isEmpty, reason: 'a command inside the container');
      expect(await suggested('docker logs --since d'), isEmpty, reason: 'the value of an option');
      expect(await suggested('docker run we'), isEmpty);
      expect(asked, hasLength(1));
    });

    test('of git come from the repository itself', () async {
      final folder = await Directory.systemTemp.createTemp("tildeck it's");
      addTearDown(() => folder.delete(recursive: true));
      Future<String> git(List<String> arguments) async {
        final result = await Process.run('git', [
          '-C',
          folder.path,
          '-c',
          'user.name=t',
          '-c',
          'user.email=t@example.com',
          ...arguments,
        ]);
        expect(result.exitCode, 0, reason: '${result.stderr}');
        return '${result.stdout}';
      }

      await git(['init', '-q', '-b', 'main']);
      await git(['commit', '-q', '--allow-empty', '-m', 'First steps']);
      await git(['branch', 'feature/one']);
      Future<String> run(String command, String input) async {
        final shell = await Process.start('sh', ['-c', command]);
        shell.stdin.write(input);
        await shell.stdin.close();
        return shell.stdout.transform(utf8.decoder).join();
      }

      final answered = Completer<void>();
      final real = ArgumentValues(run: run, changed: answered.complete);
      List<Suggestion> now() => real.suggest(ShellWord.last('git switch ')!, shellFolder: folder.path, lineNumber: 0);
      now();
      await answered.future;
      expect({for (final s in now()) s.label: s.description}, {'main': 'First steps', 'feature/one': 'First steps'});
    });

    test('never carry what was typed to the server, and names cannot run anything', () async {
      answer = "web-1 Up\nrefs/heads/x;id Bad\n";
      await suggested('docker logs typed-secret');
      expect(asked.every((a) => !a.command.contains('typed') && a.input.isEmpty), isTrue);
      expect(await suggested('git merge x'), [r'git merge x\;id | Bad']);
    });
  });

  test('words share the list with the commands that start with the typed text', () {
    const words = [
      Suggestion('git checkout', kind: SuggestionKind.option, wordLabel: 'checkout'),
      Suggestion('git cherry-pick', kind: SuggestionKind.option, wordLabel: 'cherry-pick'),
    ];
    final history = ['man git che', for (var i = 0; i < 9; i++) 'git checkout branch-$i'];
    expect(suggest('git che', history, words: words).map((s) => s.label), [
      for (var i = 8; i > 4; i--) 'git checkout branch-$i',
      'checkout',
      'cherry-pick',
    ]);
  });

  group('paths', () {
    late List<({String command, String folder})> asked;
    late int changes;
    late Completer<String>? held;
    late String answer;
    late PathCompletion paths;
    setUp(() {
      asked = [];
      changes = 0;
      held = null;
      answer = 'tildeck-answer\nhosts\nhost name\nhosts.d/\n.hosts\nother\nho\u202est\n';
      paths = PathCompletion(
        run: (command, input) {
          asked.add((command: command, folder: input));
          return held?.future ?? Future.value(answer);
        },
        changed: () => changes++,
      );
    });

    Future<List<String>> suggested(String line, {String? folder, int number = 0}) async {
      List<String> now() => [
        for (final s in paths.suggest(ShellWord.last(line)!, shellFolder: folder, lineNumber: number)) s.command,
      ];
      now();
      await pumpEventQueue();
      return now();
    }

    test('are the names that start with the word, escaped, without hidden ones', () async {
      expect(await suggested('cat /etc/ho'), [r'cat /etc/hosts', r'cat /etc/host\ name', 'cat /etc/hosts.d/']);
      expect(await suggested('cat /etc/.h'), ['cat /etc/.hosts']);
      expect(await suggested('cd /etc/ho'), ['cd /etc/hosts.d/'], reason: 'only folders for cd');
      expect(await suggested('cat "/etc/host '), ['cat "/etc/host name"']);
      expect(asked, hasLength(1), reason: 'a folder is kept for a while');
      expect(changes, 1);
    });

    test('are looked up in the folder the shell reports', () async {
      await suggested('cat ho', folder: '/srv/my site');
      expect(asked.single.folder, '/srv/my site/\n');
      await suggested('cat logs/ho', folder: '/srv');
      expect(asked.last.folder, '/srv/logs/\n');
    });

    test('are looked up again on the next line when the folder is not reported', () async {
      await suggested('cat ho');
      await suggested('cat hos');
      expect(asked, hasLength(1));
      await suggested('cat ho', number: 1);
      expect(asked, hasLength(2));
      expect(asked.last.folder, './\n');
    });

    test('at home are asked for with the home folder of the server', () async {
      expect(await suggested('cat ~/ho'), contains('cat ~/hosts'));
      expect((asked.single.command.contains(r'cd "$HOME"'), asked.single.folder), (true, './\n'));
      expect(await suggested('cat ~root/ho'), isEmpty);
    });

    test('run the same command whatever the folder is called', () async {
      await suggested(r'cat /srv/ho');
      await suggested('cat ho', folder: '/x&calc&');
      await suggested('cat ho', folder: "/x'; calc; '");
      expect({for (final (:command, folder: _) in asked) command}, hasLength(1));
      expect([for (final (command: _, :folder) in asked) folder], ['/srv/\n', '/x&calc&/\n', "/x'; calc; '/\n"]);
    });

    test('are not looked up for options and names of commands', () async {
      for (final line in ['ls -l', 'hos', 'cat ', r'cd ~']) {
        expect(await suggested(line), isEmpty, reason: line);
      }
      expect(asked, isEmpty);
      expect(await suggested('/etc/ho'), contains('/etc/hosts'));
    });

    test('are asked for once at a time, and never again after the server refuses', () async {
      held = Completer();
      paths.suggest(ShellWord.last('cat /a/h')!, shellFolder: null, lineNumber: 0);
      paths.suggest(ShellWord.last('cat /b/h')!, shellFolder: null, lineNumber: 0);
      expect(asked, hasLength(1));
      held!.completeError(StateError('refused'));
      await pumpEventQueue();
      held = null;
      expect(await suggested('cat /b/h'), isEmpty);
      expect(asked, hasLength(1));
    });

    test('stop when the server answers something else', () async {
      answer = 'This account is not available.\n';
      await suggested('cat /etc/ho');
      await suggested('cat /srv/ho');
      expect(asked, hasLength(1));
    });
  });
}
