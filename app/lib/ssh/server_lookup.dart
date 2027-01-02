import 'dart:async';

import 'package:clock/clock.dart';

typedef RunOnServer = Future<String> Function(String command, String input);
typedef _Answer = ({List<String> lines, Duration at});

class ServerLookup<K> {
  ServerLookup({required this.run, required this.changed});

  final RunOnServer run;
  final void Function() changed;

  static const mark = 'tildeck-answer';
  static const _keptFor = Duration(seconds: 15);
  static const patience = Duration(seconds: 3);
  static const _maxAnswers = 32;
  static final unsafe = RegExp('[\\x00-\\x1f\\x7f-\\x9f\\ufffd\\u200e\\u200f\\u202a-\\u202e\\u2066-\\u2069]');

  final _answers = <K, _Answer>{};
  final _clock = clock.stopwatch()..start();
  var _refused = false;
  var _looking = false;
  var _closed = false;

  bool get isRefused => _refused;

  void close() => _closed = true;

  List<String> lines(K key, String command, {String input = '', required bool mayAsk}) {
    if (_refused) return const [];
    final known = _answers[key];
    if (mayAsk && (known == null || _clock.elapsed - known.at > _keptFor)) unawaited(_look(key, command, input));
    return known?.lines ?? const [];
  }

  Future<void> _look(K key, String command, String input) async {
    if (_looking || _closed) return;
    _looking = true;
    try {
      final lines = (await run(command, input).timeout(patience)).split('\n');
      final start = lines.indexWhere((line) => line.trimRight() == mark);
      if (start < 0) {
        _refused = true;
        return;
      }
      while (_answers.length >= _maxAnswers) {
        _answers.remove(_answers.keys.first);
      }
      _answers.remove(key);
      _answers[key] = (
        lines: [
          for (final line in lines.skip(start + 1))
            if (line.isNotEmpty && !unsafe.hasMatch(line)) line,
        ],
        at: _clock.elapsed,
      );
    } catch (_) {
      _refused = true;
    } finally {
      _looking = false;
      if (!_closed) changed();
    }
  }
}

String goToTheShell({String whileItRuns = 'false'}) =>
    r'read -r _ _ _ up _ < /proc/$PPID/stat; shells=; '
    r'for parent in $PPID $up; do '
    r'for child in $(cat /proc/$parent/task/$parent/children); do '
    r'case $(readlink /proc/$child/fd/0) in /dev/pts/*) shells="$shells $child";; esac; done; '
    r'[ -z "$shells" ] || break; done 2>/dev/null; '
    r'set -- $shells; '
    r'[ $# -eq 1 ] && read -r _ _ _ _ _ _ _ front _ < /proc/$1/stat && read -r name < /proc/$front/comm && '
    r'case $front:$name in $1:*|*:sh|*:ash|*:bash|*:dash|*:fish|*:ksh|*:zsh) cd -P /proc/$front/cwd;; *) '
    '$whileItRuns;; esac 2>/dev/null || { echo ${ServerLookup.mark}; exit; }; ';
