import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/command_recorder.dart';
import 'package:xterm/xterm.dart';

import 'test_secrets.dart';

class Shell {
  Shell({int width = 80}) {
    terminal.resize(width, 24);
    recorder = CommandRecorder(terminal, commands.add);
  }

  final terminal = Terminal(maxLines: 1000);
  late final CommandRecorder recorder;
  final commands = <String>[];
  static const prompt = r'dana@web:~$ ';

  void show(String output) {
    terminal.write(output);
    recorder.written();
  }

  void type(String keys, {bool echo = true, bool atPasswordPrompt = false}) {
    for (final key in keys.split('')) {
      recorder.typed(key, atPasswordPrompt: atPasswordPrompt);
      if (echo && key != '\r') show(key);
    }
  }

  void press(String sequence, {String answer = ''}) {
    recorder.typed(sequence, atPasswordPrompt: false);
    show(answer);
  }
}

void main() {
  late Shell shell;
  setUp(() => shell = Shell()..show(Shell.prompt));

  test('a typed command is kept as typed', () {
    shell
      ..type('  df -h \r')
      ..show('\r\n/dev/sda1 40G\r\n${Shell.prompt}');
    expect(shell.commands, ['df -h']);
  });

  test('completion, recall and search are read from the screen', () {
    shell
      ..type('cd /v')
      ..press('\t', answer: 'ar/log/')
      ..press('\r', answer: '\r\n${Shell.prompt}')
      ..press('\x1b[A', answer: 'cd /var/log/')
      ..press('\r', answer: '\r\n${Shell.prompt}')
      ..press('\x12', answer: "\r(reverse-i-search)`': ")
      ..press('j', answer: "\r(reverse-i-search)`j': journalctl -xe")
      ..press('\r', answer: '\r\x1b[K${Shell.prompt}journalctl -xe\r\n${Shell.prompt}');
    expect(shell.commands, ['cd /var/log/', 'cd /var/log/', 'journalctl -xe']);
  });

  test('a suggestion after the cursor that the shell takes away is not part of the command', () {
    shell
      ..type('git ')
      ..press('\x1b[C', answer: 'status --short\x1b[14D')
      ..press('\r', answer: '\x1b[K\r\n${Shell.prompt}');
    expect(shell.commands, ['git']);
  });

  test('a recalled command is kept when a program draws over its line at once', () {
    shell
      ..press('\x1b[A', answer: 'less notes.txt')
      ..press('\r', answer: '\x1b[H\x1b[2JThe first line of the notes')
      ..press('q', answer: '\r\n${Shell.prompt}');
    expect(shell.commands, ['less notes.txt']);
  });

  test('a command whose echo comes with its output, on a screen drawn anew, is kept', () {
    shell.show('\x1b[2J\x1b[24;1H${Shell.prompt}');
    shell
      ..type('df -h\r', echo: false)
      ..show('\x1b[2J\x1b[21;1H${Shell.prompt}df -h\r\n/dev/sda1 40G\r\n\r\n${Shell.prompt}');
    expect(shell.commands, ['df -h']);
  });

  test('what is typed after the colon of an editor or a pager is not a command', () {
    shell
      ..show('\x1b[2J\x1b[24;1H:')
      ..type('q!\r')
      ..show('\r\n${Shell.prompt}');
    expect(shell.commands, isEmpty);
  });

  test('a long command is read over the rows it wraps on', () {
    shell = Shell(width: 30)..show(Shell.prompt);
    final command = 'rsync -a /srv/data/ backup:/srv/data/ --delete';
    shell
      ..press('\x1b[A', answer: command)
      ..press('\r', answer: '\r\n${Shell.prompt}');
    expect(shell.commands, [command]);
  });

  test('a slow server: the command counts once it is on the screen', () {
    shell
      ..type('uptime\r', echo: false)
      ..show('upt')
      ..show('ime\r\n up 3 days\r\n${Shell.prompt}');
    expect(shell.commands, ['uptime']);
  });

  test('what is not echoed is never kept: a password, a PIN, or one typed ahead of its prompt', () {
    final secret = testSecret();
    shell
      ..type('sudo -i\r')
      ..show('\r\n[sudo] password for dana: ')
      ..type('$secret\r', echo: false, atPasswordPrompt: true)
      ..show('\r\nEnter PIN: ')
      ..type('$secret\r', echo: false)
      ..show('\r\nEnter PIN: ')
      ..press('\t')
      ..type('$secret\r', echo: false)
      ..show('\r\nWrong\r\n')
      ..type(secret)
      ..type('\r')
      ..show('\r\n${Shell.prompt}');
    expect(shell.commands.any((c) => c.contains(secret)), isFalse, reason: 'never the password');
    expect(shell.commands, ['sudo -i']);
  });

  test('keys in a full-screen program are not commands', () {
    shell
      ..type('vim a\r')
      ..show('\r\n\x1b[?1049h')
      ..type(':wq\r')
      ..show('\x1b[?1049l${Shell.prompt}');
    expect(shell.commands, ['vim a']);
  });

  test('Ctrl+C abandons a line, and an empty one is nothing', () {
    shell
      ..type('rm -rf /tmp/x')
      ..press('\x03', answer: '^C\r\n${Shell.prompt}')
      ..type('\r')
      ..show('\r\n${Shell.prompt}');
    expect(shell.commands, isEmpty);
  });
}
