import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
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

  test('options come for the command and its subcommand, without those already typed', () {
    List<String> options(String line) => optionsFor(ShellWord.last(line)!);
    expect(options('git che'), ['checkout', 'cherry-pick']);
    expect(options('sudo systemctl rel'), ['reload']);
    expect(options('git commit --am'), ['--amend']);
    expect(options('docker compose up --det'), ['--detach']);
    expect(options('git commit --amend --am'), isEmpty);
    expect(options('echo che'), isEmpty);
    expect(options('git checkout che'), isEmpty);
    expect(options('git > che'), isEmpty);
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
      answer = 'tildeck-folder\nhosts\nhost name\nhosts.d/\n.hosts\nother\nho\u202est\n';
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
