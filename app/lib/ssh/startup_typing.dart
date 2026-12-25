import 'dart:async';

import 'command_line.dart';

class StartupTyping {
  StartupTyping(this.commandLine, this.run);

  final CommandLine commandLine;
  final void Function() run;

  static const _quiet = Duration(milliseconds: 150);
  static const _quietWithoutPassword = Duration(seconds: 1);

  bool _askedForPassword = false;
  bool _isOver = false;
  Timer? _timer;

  void outputArrived() {
    if (_isOver) return;
    if (commandLine.awaitsPassword) _askedForPassword = true;
    _timer?.cancel();
    if (!commandLine.atShellPrompt) return;
    _timer = Timer(_askedForPassword ? _quiet : _quietWithoutPassword, () {
      if (_isOver || !commandLine.atShellPrompt) return;
      cancel();
      run();
    });
  }

  void typed() {
    if (commandLine.typesAtShellPrompt) cancel();
  }

  void cancel() {
    _isOver = true;
    _timer?.cancel();
  }
}
