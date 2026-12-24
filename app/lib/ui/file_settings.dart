import 'package:flutter/material.dart';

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
          Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
          const SizedBox(height: 3),
          Text(help, style: TextStyle(color: c.muted, fontSize: 13)),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        label(t.downloadFolderLabel, t.thisDeviceOnly),
        Container(
          padding: const EdgeInsetsDirectional.fromSTEB(14, 10, 8, 10),
          decoration: BoxDecoration(
            color: c.raised,
            border: Border.all(color: c.line),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.download_rounded, size: 20, color: c.brand),
                  const SizedBox(width: 12),
                  Expanded(
                    child: device.downloadFolder == null
                        ? FutureBuilder(
                            future: _asks,
                            builder: (_, asks) =>
                                Text(asks.data == true ? t.downloadFolderAsk : t.downloadFolderSystem),
                          )
                        : Text(
                            device.downloadFolderName ?? device.downloadFolder!,
                            key: const ValueKey('downloadFolder'),
                            textDirection: TextDirection.ltr,
                            textAlign: startOf(context),
                          ),
                  ),
                ],
              ),
              OverflowBar(
                alignment: MainAxisAlignment.end,
                children: [
                  if (device.downloadFolder != null)
                    TextButton(
                      key: const ValueKey('resetDownloadFolder'),
                      onPressed: () =>
                          onChanged(device.copyWith(downloadFolder: () => null, downloadFolderName: () => null)),
                      child: Text(t.useDefault),
                    ),
                  TextButton(key: const ValueKey('chooseDownloadFolder'), onPressed: _choose, child: Text(t.choose)),
                ],
              ),
            ],
          ),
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
          label(t.programsLabel, programs.isEmpty ? t.programsNone : t.programsHelp),
          for (final MapEntry(key: extension, value: program) in programs)
            ListTile(
              key: ValueKey('program-$extension'),
              contentPadding: const EdgeInsetsDirectional.only(start: 14, end: 4),
              title: Text('.$extension', textDirection: TextDirection.ltr, textAlign: startOf(context)),
              subtitle: Text(
                program,
                textDirection: TextDirection.ltr,
                textAlign: startOf(context),
                overflow: TextOverflow.ellipsis,
              ),
              trailing: IconButton(
                key: ValueKey('removeProgram-$extension'),
                tooltip: t.deleteAction,
                icon: const Icon(Icons.close_rounded, size: 18),
                onPressed: () => onChanged(device.copyWith(openWith: {...device.openWith}..remove(extension))),
              ),
            ),
        ],
      ],
    );
  }
}
