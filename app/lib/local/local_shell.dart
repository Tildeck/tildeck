import 'dart:io';

import 'package:flutter/foundation.dart';

import '../settings/device_settings.dart';
import 'wsl_distributions.dart';

enum LocalShellKind { pwsh, windowsPowerShell, cmd, gitBash, wsl, posix, custom }

/// A shell on this computer that a local terminal can run.
class LocalShell {
  const LocalShell(this.kind, this.executable, [this.arguments = const [], this.distribution]);

  final LocalShellKind kind;
  final String executable;
  final List<String> arguments;
  final String? distribution;

  String get id => distribution == null ? kind.name : '${kind.name}:$distribution';
}

const _madeByTools = ['docker-desktop', 'rancher-desktop'];

List<String> argumentsIn(String typed) => [
  for (final word in RegExp(r'(?:[^\s"]|"[^"]*"?)+').allMatches(typed)) word[0]!.replaceAll('"', ''),
];

List<LocalShell> shellsFor(DeviceSettings settings, List<LocalShell> found) {
  final program = settings.localShellProgram;
  final shells = [
    ...found,
    if (program != null) LocalShell(LocalShellKind.custom, program, argumentsIn(settings.localShellArguments)),
  ];
  final chosen = shells.where((shell) => shell.id == settings.localShell).firstOrNull;
  return chosen == null
      ? shells
      : [
          chosen,
          for (final shell in shells)
            if (shell != chosen) shell,
        ];
}

/// Whether this platform has local terminals: the desktop ones. Widget
/// tests run as Android unless they say otherwise.
bool get localTerminalsSupported => switch (defaultTargetPlatform) {
  TargetPlatform.windows || TargetPlatform.linux || TargetPlatform.macOS => true,
  _ => false,
};

/// The shells found on this computer, the preferred one first. On Windows:
/// PowerShell 7, Windows PowerShell, Command Prompt, Git Bash, and the WSL
/// distributions.
/// Elsewhere: the user's login shell.
List<LocalShell> findLocalShells({
  bool? windows,
  Map<String, String>? environment,
  bool Function(String path)? exists,
  List<String> Function()? distributions,
}) {
  final env = environment ?? Platform.environment;
  final isFile = exists ?? (path) => File(path).existsSync();
  if (!(windows ?? Platform.isWindows)) {
    final shell = env['SHELL'];
    final path = shell != null && isFile(shell) ? shell : '/bin/sh';
    // A login shell reads the user's profile, as a terminal app's does.
    return [
      LocalShell(LocalShellKind.posix, path, const ['-l']),
    ];
  }

  // Windows keys are case-insensitive; the map from Dart is not.
  String? get(String name) {
    for (final e in env.entries) {
      if (e.key.toUpperCase() == name) return e.value;
    }
    return null;
  }

  final systemRoot = get('SYSTEMROOT') ?? r'C:\Windows';
  final system32 = '$systemRoot\\System32';
  final shells = <LocalShell>[];

  final path = [
    for (final dir in (get('PATH') ?? '').split(';'))
      if (dir.trim().isNotEmpty) dir.trim().replaceAll(RegExp(r'\\+$'), ''),
  ];
  String? firstFile(Iterable<String> candidates) => candidates.where(isFile).firstOrNull;

  var pwsh = firstFile([for (final dir in path) '$dir\\pwsh.exe']);
  final programFiles = get('PROGRAMFILES');
  if (pwsh == null && programFiles != null && isFile('$programFiles\\PowerShell\\7\\pwsh.exe')) {
    pwsh = '$programFiles\\PowerShell\\7\\pwsh.exe';
  }
  if (pwsh != null) shells.add(LocalShell(LocalShellKind.pwsh, pwsh, const ['-NoLogo']));

  final powershell = '$system32\\WindowsPowerShell\\v1.0\\powershell.exe';
  if (isFile(powershell)) shells.add(LocalShell(LocalShellKind.windowsPowerShell, powershell, const ['-NoLogo']));

  final cmd = get('COMSPEC') ?? '$system32\\cmd.exe';
  if (isFile(cmd)) shells.add(LocalShell(LocalShellKind.cmd, cmd));

  final gitBash = firstFile([
    for (final dir in path)
      if (isFile('$dir\\git.exe')) '$dir\\..\\bin\\bash.exe',
    for (final programs in [programFiles, get('PROGRAMFILES(X86)'), '${get('LOCALAPPDATA')}\\Programs'])
      if (programs != null) '$programs\\Git\\bin\\bash.exe',
  ]);
  if (gitBash != null) shells.add(LocalShell(LocalShellKind.gitBash, gitBash, const ['--login', '-i']));

  final wsl = '$system32\\wsl.exe';
  if (isFile(wsl)) {
    for (final name in (distributions ?? wslDistributions)()) {
      if (!_madeByTools.any(name.startsWith)) shells.add(LocalShell(LocalShellKind.wsl, wsl, ['-d', name], name));
    }
  }
  return shells;
}

/// Where a local terminal starts: the user's home folder.
String? localHome([Map<String, String>? environment]) {
  final env = environment ?? Platform.environment;
  return env['USERPROFILE'] ?? env['HOME'];
}
