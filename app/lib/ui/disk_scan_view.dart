import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/disk_scan.dart';
import '../theme.dart';
import 'file_texts.dart' show formatSize, ltr;
import 'panel_parts.dart';

class DiskScanView extends StatefulWidget {
  const DiskScanView({
    super.key,
    required this.scan,
    required this.onBack,
    required this.onStop,
    required this.onAgain,
    required this.onFiles,
  });

  final DiskScan scan;
  final VoidCallback onBack;
  final VoidCallback onStop;
  final VoidCallback onAgain;
  final ValueChanged<String> onFiles;

  @override
  State<DiskScanView> createState() => _DiskScanViewState();
}

class _DiskScanViewState extends State<DiskScanView> {
  List<DiskItem> get _opened => widget.scan.opened;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.scan,
    builder: (context, _) {
      final t = AppLocalizations.of(context);
      final scan = widget.scan;
      final folder = _opened.lastOrNull ?? scan.root;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 4, end: 4, bottom: 4),
            child: Row(
              children: [
                IconButton(
                  key: const ValueKey('scanBack'),
                  tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                  iconSize: 20,
                  icon: const BackButtonIcon(),
                  onPressed: _opened.isEmpty ? widget.onBack : () => setState(_opened.removeLast),
                ),
                Expanded(
                  child: Text(
                    ltr(folder?.path ?? scan.disk.mount),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: panelCode.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                if (scan.state != ScanState.running)
                  IconButton(
                    key: const ValueKey('scanAgain'),
                    tooltip: t.scanAgain,
                    iconSize: 20,
                    color: context.colors.muted,
                    icon: const Icon(Icons.refresh_rounded),
                    onPressed: widget.onAgain,
                  ),
              ],
            ),
          ),
          Expanded(
            child: switch (scan.state) {
              ScanState.running => _running(t),
              ScanState.failed => PanelNote(t.scanFailed),
              ScanState.noChannel => PanelNote(t.errNoFreeChannel),
              ScanState.done => _items(t, folder!),
            },
          ),
        ],
      );
    },
  );

  String _sizeText(int bytes) => ltr(formatSize(bytes, Localizations.localeOf(context).toString()));

  Widget _running(AppLocalizations t) {
    final DiskScan(:seen, :disk) = widget.scan;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Column(
        children: [
          LinearProgressIndicator(
            value: seen == 0 ? null : (seen / disk.used).clamp(0.0, 1.0),
            minHeight: 6,
            borderRadius: BorderRadius.circular(4),
          ),
          const SizedBox(height: 10),
          Text(
            t.usageOf(_sizeText(seen), _sizeText(disk.used)),
            style: TextStyle(color: context.colors.muted, fontSize: 12.5),
          ),
          const SizedBox(height: 14),
          OutlinedButton(key: const ValueKey('scanStop'), onPressed: widget.onStop, child: Text(t.stopScan)),
        ],
      ),
    );
  }

  Widget _items(AppLocalizations t, DiskItem folder) {
    final others = folder.others * 1000 >= folder.size && folder.others > 0;
    final isPartial = widget.scan.isPartial;
    return ListView(
      key: ObjectKey(folder),
      padding: const EdgeInsets.only(bottom: 12),
      children: [
        if (isPartial)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Text(t.scanPartial, style: TextStyle(color: context.colors.muted, fontSize: 12.5)),
          ),
        for (final item in folder.items)
          _DiskRow(
            key: ValueKey('diskItem-${item.path}'),
            name: ltr(item.name),
            nameStyle: panelCode,
            icon: item.isFolder ? Icons.folder_rounded : Icons.insert_drive_file_outlined,
            size: _sizeText(item.size),
            share: item.size / folder.size,
            onOpen: item.items.isEmpty ? null : () => setState(() => _opened.add(item)),
            onFiles: () => widget.onFiles(item.isFolder ? item.path : folder.path),
          ),
        if (others)
          _DiskRow(
            key: const ValueKey('diskOthers'),
            name: t.diskOthers,
            icon: Icons.more_horiz_rounded,
            size: _sizeText(folder.others),
            share: folder.others / folder.size,
          ),
      ],
    );
  }
}

class _DiskRow extends StatelessWidget {
  const _DiskRow({
    super.key,
    required this.name,
    this.nameStyle,
    required this.icon,
    required this.size,
    required this.share,
    this.onOpen,
    this.onFiles,
  });

  final String name;
  final TextStyle? nameStyle;
  final IconData icon;
  final String size;
  final double share;
  final VoidCallback? onOpen;
  final VoidCallback? onFiles;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsetsDirectional.only(start: 16, end: 4),
      horizontalTitleGap: 12,
      minLeadingWidth: 20,
      leading: Icon(icon, size: 20, color: onOpen == null ? c.muted : c.brand),
      title: Row(
        spacing: 8,
        children: [
          Expanded(
            child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: nameStyle),
          ),
          Text(size, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
        ],
      ),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 6),
        child: LinearProgressIndicator(
          value: share.clamp(0.0, 1.0),
          minHeight: 4,
          color: c.brand,
          backgroundColor: c.brand.withValues(alpha: 0.18),
          borderRadius: BorderRadius.circular(4),
        ),
      ),
      trailing: onFiles == null
          ? const SizedBox(width: 40)
          : IconButton(
              tooltip: AppLocalizations.of(context).openFiles,
              iconSize: 20,
              visualDensity: VisualDensity.compact,
              color: c.muted,
              icon: const Icon(Icons.folder_open_rounded),
              onPressed: onFiles,
            ),
      onTap: onOpen,
    );
  }
}
