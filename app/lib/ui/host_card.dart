import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/host_settings.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'action_menu.dart';
import 'host_actions.dart';
import 'copy_to_vault.dart';
import 'host_avatar.dart';
import 'mouse_drag.dart';
import 'tags.dart';
import 'vault_switcher.dart';

enum HostCardShape { card, row }

class DraggedHosts {
  const DraggedHosts(this.vault, this.hosts);

  final Vault vault;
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
    this.connected,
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
  final ValueListenable<Set<String>>? connected;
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
  String get _ref => widget.vault.refTo(_host.id);

  List<PopupMenuEntry<HostAction>> _menu(AppLocalizations t) => hostMenu(
    t,
    _host,
    files: widget.files,
    logs: widget.logs,
    changes: widget.vault.takesChanges,
    copies: mayCopyFrom(widget.vault),
    ownSignIn: signsInAsTheUser(widget.vault, _host),
  );

  Future<void> _contextMenu(Offset at) async {
    final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
    final action = await showMenu<HostAction>(
      context: context,
      position: RelativeRect.fromRect(at & const Size(1, 1), Offset.zero & overlay.size),
      items: _menu(AppLocalizations.of(context)),
    );
    if (action != null) widget.onAction(action);
  }

  @override
  Widget build(BuildContext context) {
    final dragged = widget.dragged;
    final card = widget.shape == HostCardShape.card ? _card(context) : _row(context);
    if (dragged == null) return card;
    final hosts = dragged();
    return MouseDrag(
      data: DraggedHosts(widget.vault, hosts),
      icon: Icons.dns_outlined,
      label: hosts.length == 1 ? hosts.single.name : AppLocalizations.of(context).hostsCounted(hosts.length),
      onMove: (position) => widget.onDragUpdate?.call(position),
      onEnd: () => widget.onDragEnd?.call(),
      child: card,
    );
  }

  Widget _card(BuildContext context) {
    final c = context.colors;
    final shape = context.shape;
    final round = BorderRadius.circular(shape.cardRadius);
    final marked = widget.selected || widget.open;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        transform: Matrix4.translationValues(0, _hover ? -1 : 0, 0),
        decoration: BoxDecoration(
          borderRadius: round,
          boxShadow: shape.cardShadow(c, lifted: _hover || marked),
        ),
        child: Material(
          color: widget.selected
              ? Color.alphaBlend(c.brand.withValues(alpha: 0.12), c.raised)
              : (_hover ? c.cardHover : c.raised),
          shape: RoundedRectangleBorder(
            borderRadius: round,
            side: BorderSide(
              color: marked
                  ? c.brand
                  : _hover
                  ? c.brand.withValues(alpha: 0.45)
                  : c.cardLine,
              width: marked ? 1.5 : 1,
            ),
          ),
          child: _tappable(
            borderRadius: round,
            child: Padding(
              padding: EdgeInsetsDirectional.fromSTEB(12, shape.cardPadding, 2, shape.cardPadding),
              child: Row(
                crossAxisAlignment: shape.layered ? CrossAxisAlignment.center : CrossAxisAlignment.start,
                children: [
                  _avatar(shape.mark),
                  const SizedBox(width: 12),
                  Expanded(child: _about(context)),
                  _connectedDot(context),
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
              _connectedDot(context),
              _menuButton(context),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tappable({BorderRadius? borderRadius, required Widget child}) => InkWell(
    key: ValueKey('host-$_ref'),
    borderRadius: borderRadius,
    onTap: widget.onTap,
    onSecondaryTapUp: (d) => _contextMenu(d.globalPosition),
    onLongPress: widget.onLongPress,
    child: child,
  );

  Widget _avatar(double size) {
    if (!widget.selected) return HostAvatar.of(_host, key: ValueKey('avatar-$_ref'), size: size);
    final c = context.colors;
    return Container(
      key: ValueKey('selected-$_ref'),
      width: size,
      height: size,
      decoration: BoxDecoration(color: c.brand, borderRadius: BorderRadius.circular(size * 0.27)),
      child: Icon(Icons.check_rounded, color: c.brandContrast, size: size * 0.6),
    );
  }

  Widget _connectedDot(BuildContext context) {
    final connected = widget.connected;
    if (connected == null || !context.shape.layered) return const SizedBox.shrink();
    return ValueListenableBuilder(
      valueListenable: connected,
      builder: (context, hosts, _) => !hosts.contains(_ref)
          ? const SizedBox.shrink()
          : Tooltip(
              message: AppLocalizations.of(context).statusConnected,
              child: Container(
                key: ValueKey('connected-$_ref'),
                width: 8,
                height: 8,
                margin: const EdgeInsetsDirectional.only(start: 8),
                decoration: BoxDecoration(shape: BoxShape.circle, color: context.colors.success),
              ),
            ),
    );
  }

  Widget _menuButton(BuildContext context) {
    final t = AppLocalizations.of(context);
    return ActionMenuButton<HostAction>(
      key: ValueKey('hostMenu-$_ref'),
      tooltip: t.moreActions,
      iconSize: 18,
      iconColor: context.colors.muted,
      onSelected: widget.onAction,
      about: _sheetHeader(context),
      itemBuilder: (_) => _menu(t),
    );
  }

  Widget _sheetHeader(BuildContext context) => Row(
    children: [
      HostAvatar.of(_host, size: context.shape.mark),
      const SizedBox(width: 12),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [_name(context), const SizedBox(height: 2), _address(context)],
        ),
      ),
    ],
  );

  Widget _name(BuildContext context) => Text(
    _host.name,
    style: TextStyle(fontWeight: FontWeight.w700, fontSize: context.shape.text(14.5)),
  );

  Widget _address(BuildContext context) => Text(
    withInheritedAddress(widget.vault, _host).label,
    textDirection: TextDirection.ltr,
    textAlign: Directionality.of(context) == TextDirection.rtl ? TextAlign.right : TextAlign.left,
    overflow: TextOverflow.ellipsis,
    style: TextStyle(color: context.colors.muted, fontSize: context.shape.smallText(12.5)),
  );

  Widget _about(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final host = _host;
    final small = TextStyle(color: c.muted, fontSize: 11.5);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _name(context),
        const SizedBox(height: 2),
        _address(context),
        if (jumpChainOf(widget.vault, host) case [final nearest, ...])
          Text(t.viaHost(nearest.name), key: ValueKey('via-$_ref'), overflow: TextOverflow.ellipsis, style: small),
        if (host.cloud case CloudOrigin(
          :final provider,
          :final linkId,
          :final absence?,
        ) when widget.vault.entry<CloudLinkEntry>(linkId) != null)
          Row(
            key: ValueKey('absent-$_ref'),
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
              key: ValueKey('notes-$_ref'),
              children: [
                Icon(Icons.sticky_note_2_outlined, size: 13, color: c.muted),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(host.notes.split('\n').first, overflow: TextOverflow.ellipsis, style: small),
                ),
              ],
            ),
          ),
        if (VaultBadge.of(widget.vault) case final badge?) ...[
          const SizedBox(height: 6),
          Align(alignment: AlignmentDirectional.centerStart, child: badge),
        ],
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
