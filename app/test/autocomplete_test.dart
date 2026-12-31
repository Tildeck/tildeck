import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/autocomplete.dart';
import 'package:tildeck/ssh/password_prompt.dart';
import 'package:tildeck/vault/models.dart';

void main() {
  test('history comes from bash, zsh, and fish files, newest last, each command once', () {
    final history = parseHistory(
      [
        'ls -la',
        ': 1700000000:0;git status',
        '- cmd: docker ps',
        '  when: 1700000001',
        '#1700000002',
        'ls -la',
        '',
        'sudo systemctl restart nginx',
      ].join('\n'),
    );
    expect(history, ['git status', 'docker ps', 'ls -la', 'sudo systemctl restart nginx']);
  });

  test('a command of the history never holds an Enter', () {
    expect(parseHistory('ls\r\nuptime\rreboot\n\r\ndf\r\r\n'), ['ls', 'uptime', 'reboot', 'df']);
  });

  test('suggestions: snippets first, then commands that start with the text, then ones that contain it', () {
    final history = ['git status', 'git log --oneline', 'tail -f /var/log/git.log', 'git status'];
    const pull = SnippetEntry(id: 's', name: 'git-pull-all', command: 'git pull --all');
    final s = suggest('git', history, snippets: [pull]);
    expect(s.map((x) => x.command), ['git pull --all', 'git status', 'git log --oneline', 'tail -f /var/log/git.log']);
    expect(s.first.snippet, pull);
    for (final part in ['pull', 'ALL']) {
      expect(suggest(part, const [], snippets: [pull]).single.snippet, pull, reason: 'any part of a name or command');
    }
    expect(suggest('g', history), isEmpty, reason: 'one character is too little');
    expect(suggest('git status', history).map((x) => x.command), isNot(contains('git status')));
  });

  test('the typed line is followed through typing, Backspace, Ctrl+U, and Enter', () {
    final line = LineTracker()..feed('sudo systemctl');
    expect(line.line, 'sudo systemctl');
    line.feed('\x7f\x7f');
    expect(line.line, 'sudo systemc');
    line.feed('\x15');
    expect(line.line, '');
    line.feed('ls\x1b[A');
    expect(line.line, isNull, reason: 'history recall changes the line unseen');
    line.feed('\r');
    expect(line.line, '');
    line.feed('cd /e\t');
    expect(line.line, isNull, reason: 'Tab completion changes the line unseen');
  });

  test('a very long line is not followed, and does not hold the app up', () {
    final time = Stopwatch()..start();
    final line = LineTracker()..feed('a' * (400 * 1024));
    expect(line.line, isNull);
    expect(time.elapsed, lessThan(const Duration(seconds: 2)));
    line.feed('\rls');
    expect(line.line, 'ls');
  });

  test('completing continues the typed text, or replaces it', () {
    expect(completionInput('git st', 'git status'), 'atus');
    expect(completionInput('log', 'tail -f /var/log/app.log'), '\x7f\x7f\x7ftail -f /var/log/app.log');
  });

  test('password prompts are recognized, and other lines are not', () {
    for (final prompt in [
      '[sudo] password for ops: ',
      'Password:',
      "Enter passphrase for key '/home/ops/.ssh/id_ed25519': ",
      'root@db.example.com\'s password: ',
    ]) {
      expect(isPasswordPrompt(prompt), isTrue, reason: prompt);
    }
    for (final line in ['passwd: password updated successfully', r'ops@web:~$ ', 'Password changed.']) {
      expect(isPasswordPrompt(line), isFalse, reason: line);
    }
  });

  test('a question to answer with yes or no is recognized, and other lines are not', () {
    for (final question in [
      'Do you want to continue? [Y/n] ',
      'Is this ok [y/N]: ',
      'rm: proceed? (yes/no)',
      'Are you sure you want to continue connecting (yes/no/[fingerprint])? ',
    ]) {
      expect(isYesNoQuestion(question), isTrue, reason: question);
    }
    for (final line in ['Do you want to continue? [Y/n] y', r'ops@web:~$ ', 'usage: tool [y/N] file', '[in/out] ']) {
      expect(isYesNoQuestion(line), isFalse, reason: line);
    }
  });

  test('a very long line does not hold up the app', () {
    const length = 20000;
    final spaces = ' ' * length;
    final reading = Stopwatch()..start();
    for (final line in [
      'Continue? (y/n)${spaces}x',
      'password$spaces',
      '${spaces}password${spaces}x',
      r'(y/n)$ ' * (length ~/ 7),
      '(y/n${'/a' * length}',
    ]) {
      isYesNoQuestion(line);
      isPasswordPrompt(line);
      isShellPrompt(line);
    }
    expect(reading.elapsed, lessThan(const Duration(seconds: 1)));
    expect(isYesNoQuestion('Continue? (y/n)$spaces'), isTrue);
    expect(isYesNoQuestion('${'a file ' * 200}: remove it? (y/n) '), isTrue);
  });
}
