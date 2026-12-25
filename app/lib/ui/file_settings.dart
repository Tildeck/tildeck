import 'package:flutter/material.dart';

import '../files/entry.dart';
import '../files/files_platform.dart';
import '../l10n/app_localizations.dart';
import '../settings/device_settings.dart';
import '../theme.dart';
import 'file_texts.dart';

class FileSettings extends StatefulWidget {
  const FileSettings({super.key, required this.device, required this.onChanged, this.platform = const FilesPlatform()});

  final DeviceSettings device;
  final ValueChanged<DeviceSettings> onChanged;
  final FilesPlatform platform;

  @override
  State<FileSettings> createState() => _FileSettingsState();
}

class _FileSettingsState extends State<FileSettings> {
  late final Future<bool> _asks = widget.platform.asksForDownloadFolder();
  late final _editor = TextEditingController(text: widget.device.terminalEditor);

  @override
  void didUpdateWidget(FileSettings old) {
    super.didUpdateWidget(old);
    final editor = widget.device.terminalEditor ?? '';
    if (editor != _editor.text.trim()) _editor.text = editor;
  }

  @override
  void dispose() {
    _editor.dispose();
    super.dispose();
  }

  Future<void> _choose() async {
    final FileSettings(:device, :onChanged, :platform) = widget;
    final folder = await platform.chooseDownloadFolder(from: device.downloadFolder);
    if (folder == null) return;
    onChanged(device.copyWith(downloadFolder: () => folder.address, downloadFolderName: () => folder.name));
  }

  Future<void> _chooseTextEditor() async {
    final program = await widget.platform.chooseProgram();
    if (program != null && mounted) widget.onChanged(widget.device.copyWith(textEditor: () => program));
  }

  @override
  Widget build(BuildContext context) {
    final FileSettings(:device, :onChanged, :platform) = widget;
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final programs = device.openWith.entries.toList()..sort((a, b) => a.key.compareTo(b.key));
    Widget label(String title, String help) => Padding(
      padding: const EdgeInsets.only(top: 22, bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: context.shape.text(15)),
          ),
          const SizedBox(height: 3),
          Text(help, style: TextStyle(color: c.muted, fontSize: 13)),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        label(t.downloadFolderLabel, t.thisDeviceOnly),
        _ChosenPath(
          name: 'DownloadFolder',
          icon: Icons.download_rounded,
          path: device.downloadFolder == null ? null : device.downloadFolderName ?? device.downloadFolder,
          byDefault: FutureBuilder(
            future: _asks,
            builder: (_, asks) => Text(asks.data == true ? t.downloadFolderAsk : t.downloadFolderSystem),
          ),
          onChoose: _choose,
          onReset: () => onChanged(device.copyWith(downloadFolder: () => null, downloadFolderName: () => null)),
        ),
        label(t.terminalEditorLabel, t.terminalEditorHelp),
        TextField(
          key: const ValueKey('terminalEditor'),
          controller: _editor,
          autocorrect: false,
          enableSuggestions: false,
          textDirection: TextDirection.ltr,
          textAlign: startOf(context),
          style: const TextStyle(fontFamily: 'JetBrainsMono'),
          decoration: const InputDecoration(hintText: r'$EDITOR', hintTextDirection: TextDirection.ltr),
          onChanged: (typed) {
            final editor = typed.trim();
            onChanged(device.copyWith(terminalEditor: () => editor.isEmpty ? null : editor));
          },
        ),
        if (platform.opensPrograms) ...[
          label(t.textEditorLabel, t.textEditorHelp),
          _ChosenPath(
            name: 'TextEditor',
            icon: Icons.edit_note_rounded,
            path: device.textEditor,
            byDefault: Text(t.textEditorOwn),
            onChoose: _chooseTextEditor,
            onReset: () => onChanged(device.copyWith(textEditor: () => null)),
          ),
          label(t.programsLabel, programs.isEmpty ? t.programsNone : t.programsHelp),
          for (final MapEntry(key: kind, value: program) in programs)
            ListTile(
              key: ValueKey('program-$kind'),
              contentPadding: const EdgeInsetsDirectional.only(start: 14, end: 4),
              title: Text(fileKindLabel(kind), textDirection: TextDirection.ltr, textAlign: startOf(context)),
              subtitle: Text(
                program,
                textDirection: TextDirection.ltr,
                textAlign: startOf(context),
                overflow: TextOverflow.ellipsis,
              ),
              trailing: IconButton(
                key: ValueKey('removeProgram-$kind'),
                tooltip: t.deleteAction,
                icon: const Icon(Icons.close_rounded, size: 18),
                onPressed: () => onChanged(device.copyWith(openWith: {...device.openWith}..remove(kind))),
              ),
            ),
        ],
      ],
    );
  }
}

class _ChosenPath extends StatelessWidget {
  const _ChosenPath({
    required this.name,
    required this.icon,
    required this.path,
    required this.byDefault,
    required this.onChoose,
    required this.onReset,
  });

  final String name;
  final IconData icon;
  final String? path;
  final Widget byDefault;
  final VoidCallback onChoose;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(14, 10, 8, 10),
      decoration: BoxDecoration(
        color: c.raised,
        border: Border.all(color: c.cardLine),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(icon, size: 20, color: c.brand),
              const SizedBox(width: 12),
              Expanded(
                child: switch (path) {
                  null => byDefault,
                  final path => Text(
                    path,
                    key: ValueKey('chosen$name'),
                    textDirection: TextDirection.ltr,
                    textAlign: startOf(context),
                  ),
                },
              ),
            ],
          ),
          OverflowBar(
            alignment: MainAxisAlignment.end,
            children: [
              if (path != null) TextButton(key: ValueKey('reset$name'), onPressed: onReset, child: Text(t.useDefault)),
              TextButton(key: ValueKey('choose$name'), onPressed: onChoose, child: Text(t.choose)),
            ],
          ),
        ],
      ),
    );
  }
}
