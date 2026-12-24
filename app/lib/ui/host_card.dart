import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/host_settings.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'host_actions.dart';
import 'host_avatar.dart';
import 'tags.dart';

enum HostCardShape { card, row }

bool get _draggingSelectsHosts =>
    !kIsWeb &&
    const {TargetPlatform.windows, TargetPlatform.linux, TargetPlatform.macOS}.contains(defaultTargetPlatform);

class DraggedHosts {
  const DraggedHosts(this.hosts);

  final List<HostEntry> hosts;
}

class HostCard extends StatefulWidget {
  const HostCard({
    super.key,
    required this.vault,
    required this.host,
    this.shape = HostCardShape.card,
    this.selected = false,
    this.open = false,
    this.activeTags = const {},
    required this.files,
    required this.logs,
    required this.onTap,
    required this.onLongPress,
    required this.onAction,
    this.onTag,
    this.dragged,
    this.onDragUpdate,
    this.onDragEnd,
  });

  final Vault vault;
  final HostEntry host;
  final HostCardShape shape;
  final bool selected;
  final bool open;
  final Set<String> activeTags;
  final bool files;
  final bool logs;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final ValueChanged<HostAction> onAction;
  final ValueChanged<String>? onTag;
  final List<HostEntry> Function()? dragged;
  final ValueChanged<Offset>? onDragUpdate;
  final VoidCallback? onDragEnd;

  @override
  State<HostCard> createState() => _HostCardState();
}

class _HostCardState extends State<HostCard> {
  var _hover = false;

  HostEntry get _host => widget.host;

  Future<void> _contextMenu(Offset at) async {
    final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
    final action = await showMenu<HostAction>(
      context: context,
      position: RelativeRect.fromRect(at & const Size(1, 1), Offset.zero & overlay.size),
      items: hostMenu(AppLocalizations.of(context), _host, files: widget.files, logs: widget.logs),
    );
    if (action != null) widget.onAction(action);
  }

  @override
  Widget build(BuildContext context) {
    final dragged = widget.dragged;
    final card = widget.shape == HostCardShape.card ? _card(context) : _row(context);
    if (dragged == null || !_draggingSelectsHosts) return card;
    final hosts = dragged();
    return Draggable<DraggedHosts>(
      data: DraggedHosts(hosts),
      dragAnchorStrategy: pointerDragAnchorStrategy,
      onDragUpdate: (d) => widget.onDragUpdate?.call(d.globalPosition),
      onDragEnd: (_) => widget.onDragEnd?.call(),
      feedback: _DragChip(hosts: hosts),
      child: card,
    );
  }

  Widget _card(BuildContext context) {
    final c = context.colors;
    final marked = widget.selected || widget.open;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        transform: Matrix4.translationValues(0, _hover ? -1 : 0, 0),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          boxShadow: [if (_hover || marked) BoxShadow(color: c.shadow, blurRadius: 14, offset: const Offset(0, 4))],
        ),
        child: Material(
          color: widget.selected ? Color.alphaBlend(c.brand.withValues(alpha: 0.12), c.raised) : c.raised,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(
              color: marked
                  ? c.brand
                  : _hover
                  ? c.brand.withValues(alpha: 0.45)
                  : c.line,
              width: marked ? 1.5 : 1,
            ),
          ),
          child: _tappable(
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(12, 10, 2, 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _avatar(38),
                  const SizedBox(width: 12),
                  Expanded(child: _about(context)),
                  _menuButton(context),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _row(BuildContext context) {
    final c = context.colors;
    return Material(
      color: widget.selected || widget.open ? c.brand.withValues(alpha: 0.12) : Colors.transparent,
      child: _tappable(
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(14, 9, 2, 9),
          child: Row(
            children: [
              _avatar(36),
              const SizedBox(width: 14),
              Expanded(child: _about(context)),
              _menuButton(context),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tappable({BorderRadius? borderRadius, required Widget child}) => InkWell(
    key: ValueKey('host-${_host.id}'),
    borderRadius: borderRadius,
    onTap: widget.onTap,
    onSecondaryTapUp: (d) => _contextMenu(d.globalPosition),
    onLongPress: widget.onLongPress,
    child: child,
  );

  Widget _avatar(double size) {
    if (!widget.selected) return HostAvatar.of(_host, key: ValueKey('avatar-${_host.id}'), size: size);
    final c = context.colors;
    return Container(
      key: ValueKey('selected-${_host.id}'),
      width: size,
      height: size,
      decoration: BoxDecoration(color: c.brand, borderRadius: BorderRadius.circular(size * 0.27)),
      child: Icon(Icons.check_rounded, color: c.brandContrast, size: size * 0.6),
    );
  }

  Widget _menuButton(BuildContext context) {
    final t = AppLocalizations.of(context);
    return PopupMenuButton<HostAction>(
      key: ValueKey('hostMenu-${_host.id}'),
      tooltip: t.moreActions,
      iconSize: 18,
      iconColor: context.colors.muted,
      onSelected: widget.onAction,
      itemBuilder: (_) => hostMenu(t, _host, files: widget.files, logs: widget.logs),
    );
  }

  Widget _about(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final host = _host;
    final small = TextStyle(color: c.muted, fontSize: 11.5);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          host.name,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5),
        ),
        const SizedBox(height: 2),
        Text(
          withInheritedAddress(widget.vault, host).label,
          textDirection: TextDirection.ltr,
          textAlign: Directionality.of(context) == TextDirection.rtl ? TextAlign.right : TextAlign.left,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: c.muted, fontSize: 12.5),
        ),
        if (jumpChainOf(widget.vault, host) case [final nearest, ...])
          Text(t.viaHost(nearest.name), key: ValueKey('via-${host.id}'), overflow: TextOverflow.ellipsis, style: small),
        if (host.cloud case CloudOrigin(
          :final provider,
          :final linkId,
          :final absence?,
        ) when widget.vault.entry<CloudLinkEntry>(linkId) != null)
          Row(
            key: ValueKey('absent-${host.id}'),
            children: [
              Icon(Icons.cloud_off_outlined, size: 13, color: absence == CloudAbsence.gone ? c.danger : c.muted),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  absence == CloudAbsence.gone ? t.cloudGone(provider.title) : t.cloudLeftOutShort,
                  overflow: TextOverflow.ellipsis,
                  style: small,
                ),
              ),
            ],
          ),
        if (host.notes.isNotEmpty)
          Tooltip(
            message: host.notes,
            child: Row(
              key: ValueKey('notes-${host.id}'),
              children: [
                Icon(Icons.sticky_note_2_outlined, size: 13, color: c.muted),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(host.notes.split('\n').first, overflow: TextOverflow.ellipsis, style: small),
                ),
              ],
            ),
          ),
        if (host.tags.isNotEmpty) ...[
          const SizedBox(height: 6),
          Wrap(
            spacing: 5,
            runSpacing: 4,
            children: [
              for (final tag in host.tags)
                TagChip(
                  tag,
                  selected: widget.activeTags.contains(tag),
                  onTap: widget.onTag == null ? null : () => widget.onTag!(tag),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _DragChip extends StatelessWidget {
  const _DragChip({required this.hosts});

  final List<HostEntry> hosts;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = AppLocalizations.of(context);
    return Material(
      color: Colors.transparent,
      child: Container(
        margin: const EdgeInsets.only(left: 12, top: 8),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: c.brand,
          borderRadius: BorderRadius.circular(10),
          boxShadow: [BoxShadow(color: c.shadow, blurRadius: 14, offset: const Offset(0, 4))],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.dns_outlined, size: 16, color: c.brandContrast),
            const SizedBox(width: 8),
            Text(
              hosts.length == 1 ? hosts.single.name : t.hostsCounted(hosts.length),
              style: TextStyle(color: c.brandContrast, fontWeight: FontWeight.w600, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }
}
