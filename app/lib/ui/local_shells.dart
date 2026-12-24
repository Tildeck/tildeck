import 'package:flutter/material.dart';

import '../files/files_platform.dart';
import '../l10n/app_localizations.dart';
import '../local/local_shell.dart';
import '../settings/device_settings.dart';
import '../ssh/ssh_connector.dart' show ConnectionTarget;

String localShellName(AppLocalizations t, LocalShell shell) => switch (shell.kind) {
  LocalShellKind.pwsh => 'PowerShell',
  LocalShellKind.windowsPowerShell => 'Windows PowerShell',
  LocalShellKind.cmd => t.shellCmd,
  LocalShellKind.gitBash => 'Git Bash',
  LocalShellKind.wsl => '${shell.distribution} (WSL)',
  LocalShellKind.posix => t.localTerminal,
  LocalShellKind.custom => shell.executable.split(RegExp(r'[\\/]')).last,
};

class LocalTerminalButton extends StatelessWidget {
  const LocalTerminalButton({super.key, required this.shells, required this.onOpen});

  final List<LocalShell> shells;
  final ValueChanged<ConnectionTarget> onOpen;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    void open(LocalShell shell) => onOpen(ConnectionTarget.local(shell, localShellName(t, shell)));
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          key: const ValueKey('openLocalTerminal'),
          tooltip: '${t.localTerminal}: ${localShellName(t, shells.first)}',
          icon: const Icon(Icons.terminal_rounded),
          onPressed: () => open(shells.first),
        ),
        if (shells.length > 1)
          PopupMenuButton<LocalShell>(
            key: const ValueKey('chooseLocalTerminal'),
            tooltip: t.chooseLocalTerminal,
            padding: EdgeInsets.zero,
            onSelected: open,
            itemBuilder: (_) => [
              for (final shell in shells)
                PopupMenuItem(
                  key: ValueKey('localShell-${shell.id}'),
                  value: shell,
                  child: Text(localShellName(t, shell)),
                ),
            ],
            child: const Padding(
              padding: EdgeInsets.symmetric(vertical: 10, horizontal: 2),
              child: Icon(Icons.arrow_drop_down_rounded, size: 22),
            ),
          ),
      ],
    );
  }
}

class LocalShellSettings extends StatefulWidget {
  const LocalShellSettings({
    super.key,
    required this.device,
    required this.onChanged,
    this.shells,
    this.platform = const FilesPlatform(),
  });

  final DeviceSettings device;
  final ValueChanged<DeviceSettings> onChanged;
  final List<LocalShell>? shells;
  final FilesPlatform platform;

  @override
  State<LocalShellSettings> createState() => _LocalShellSettingsState();
}

class _LocalShellSettingsState extends State<LocalShellSettings> {
  late final _found = widget.shells ?? findLocalShells();
  late final _program = TextEditingController(text: widget.device.localShellProgram);
  late final _arguments = TextEditingController(text: widget.device.localShellArguments);

  DeviceSettings get _device => widget.device;

  @override
  void didUpdateWidget(LocalShellSettings old) {
    super.didUpdateWidget(old);
    for (final (field, value) in [
      (_program, _device.localShellProgram ?? ''),
      (_arguments, _device.localShellArguments),
    ]) {
      if (field.text.trim() != value) field.text = value;
    }
  }

  @override
  void dispose() {
    _program.dispose();
    _arguments.dispose();
    super.dispose();
  }

  void _setProgram(String path) =>
      widget.onChanged(_device.copyWith(localShellProgram: () => path.trim().isEmpty ? null : path.trim()));

  Future<void> _browse() async {
    final path = await widget.platform.chooseProgram();
    if (path == null || !mounted) return;
    _program.text = path;
    _setProgram(path);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final custom = LocalShellKind.custom.name;
    final options = {for (final shell in _found) shell.id: localShellName(t, shell), custom: t.anotherProgram};
    final chosen = options.containsKey(_device.localShell) ? _device.localShell! : options.keys.first;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<String>(
          key: const ValueKey('localShell'),
          initialValue: chosen,
          isExpanded: true,
          items: [
            for (final MapEntry(key: id, value: name) in options.entries)
              DropdownMenuItem(value: id, child: Text(name)),
          ],
          onChanged: (id) => widget.onChanged(_device.copyWith(localShell: () => id)),
        ),
        if (chosen == custom) ...[
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('localShellProgram'),
                  controller: _program,
                  textDirection: TextDirection.ltr,
                  autocorrect: false,
                  onChanged: _setProgram,
                  decoration: InputDecoration(labelText: t.programPathLabel),
                ),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: TextButton(key: const ValueKey('chooseLocalShell'), onPressed: _browse, child: Text(t.choose)),
              ),
            ],
          ),
          const SizedBox(height: 14),
          TextField(
            key: const ValueKey('localShellArguments'),
            controller: _arguments,
            textDirection: TextDirection.ltr,
            autocorrect: false,
            onChanged: (v) => widget.onChanged(_device.copyWith(localShellArguments: v.trim())),
            decoration: InputDecoration(labelText: t.programArgumentsLabel, helperText: t.programArgumentsHelp),
          ),
        ],
      ],
    );
  }
}
