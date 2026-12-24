import '../local/local_shell.dart';
import '../ssh/shell_quote.dart';

String droppedPathsInput(List<String> paths, LocalShellKind shell) =>
    '${[for (final path in paths) _wordFor(shell, path)].join(' ')} ';

String _wordFor(LocalShellKind shell, String path) => switch (shell) {
  LocalShellKind.pwsh || LocalShellKind.windowsPowerShell => quoteForPowerShell(path),
  LocalShellKind.cmd => quoteForCmd(path),
  LocalShellKind.wsl => quoteForShell(pathInWsl(path)),
  _ => quoteForShell(path),
};
