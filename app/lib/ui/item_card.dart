import 'package:flutter/material.dart';

import '../theme.dart';
import 'desktop_sidebar.dart';
import 'grouped_list.dart';

class ItemCard extends StatefulWidget {
  const ItemCard({
    super.key,
    this.tapKey,
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.iconColor,
    this.latinTitle = false,
    this.selected = false,
    this.open = false,
    this.onLongPress,
  });

  final Key? tapKey;
  final IconData icon;
  final String title;
  final Widget? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;

  final Color? iconColor;

  final bool latinTitle;
  final bool selected;
  final bool open;
  final VoidCallback? onLongPress;

  @override
  State<ItemCard> createState() => _ItemCardState();
}

class _ItemCardState extends State<ItemCard> {
  var _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final accent = widget.iconColor ?? c.brand;
    final grouped = GroupedRow.holds(context);
    final lit = _hover && widget.onTap != null && !grouped;
    final shape = context.shape;
    final round = BorderRadius.circular(grouped ? 0 : shape.cardRadius);
    final marked = (widget.selected || widget.open) && !grouped;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        transform: Matrix4.translationValues(0, lit ? -1 : 0, 0),
        decoration: BoxDecoration(
          borderRadius: round,
          boxShadow: shape.cardShadow(c, lifted: lit),
        ),
        child: Material(
          color: widget.selected
              ? Color.alphaBlend(c.brand.withValues(alpha: 0.12), c.raised)
              : (lit ? c.cardHover : c.raised),
          shape: RoundedRectangleBorder(
            borderRadius: round,
            side: BorderSide(
              color: marked
                  ? c.brand
                  : lit
                  ? c.brand.withValues(alpha: 0.45)
                  : c.cardLine,
              width: marked ? 1.5 : 1,
            ),
          ),
          child: InkWell(
            key: widget.tapKey,
            borderRadius: round,
            onTap: widget.onTap,
            onLongPress: widget.onLongPress,
            child: Padding(
              padding: EdgeInsetsDirectional.fromSTEB(12, shape.cardPadding, 4, shape.cardPadding),
              child: Row(
                children: [
                  ItemTile(icon: widget.icon, color: accent, selected: widget.selected),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          widget.title,
                          textDirection: widget.latinTitle ? TextDirection.ltr : null,
                          textAlign: widget.latinTitle && Directionality.of(context) == TextDirection.rtl
                              ? TextAlign.right
                              : null,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontWeight: FontWeight.w700, fontSize: shape.text(14.5)),
                        ),
                        if (widget.subtitle != null) ...[
                          const SizedBox(height: 2),
                          DefaultTextStyle.merge(
                            style: TextStyle(color: c.muted, fontSize: shape.smallText(12.5)),
                            child: widget.subtitle!,
                          ),
                        ],
                      ],
                    ),
                  ),
                  ?widget.trailing,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class ItemTile extends StatelessWidget {
  const ItemTile({super.key, required this.icon, required this.color, required this.selected});

  final IconData icon;
  final Color color;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      width: context.shape.mark,
      height: context.shape.mark,
      decoration: BoxDecoration(
        color: selected ? c.brand : color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
      ),
      child: selected
          ? Icon(
              Icons.check_rounded,
              key: const ValueKey('selectedItem'),
              size: context.shape.layered ? 19 : 23,
              color: c.brandContrast,
            )
          : Icon(icon, size: context.shape.layered ? 18 : 20, color: color),
    );
  }
}

class ItemGrid extends StatelessWidget {
  const ItemGrid({super.key, required this.children, this.minWidth = 320});

  final List<Widget> children;
  final double minWidth;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final phone = context.shape.phone;
      final gap = phone ? 0.0 : context.shape.cardGap;
      final columns = phone ? 1 : ((box.maxWidth + gap) / (minWidth + gap)).floor().clamp(1, 4);
      final width = (box.maxWidth - gap * (columns - 1)) / columns;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (final (i, child) in children.indexed)
            SizedBox(
              width: width,
              child: GroupedRow(first: i == 0, last: i == children.length - 1, child: child),
            ),
        ],
      );
    },
  );
}

EdgeInsets listPadding(BuildContext context, {double bottom = 24}) {
  final side = isDesktopLayout(context) ? 28.0 : 12.0;
  return EdgeInsets.fromLTRB(side, 12, side, bottom + roomForNavigationButtons(context));
}

double roomForNavigationButtons(BuildContext context) => MediaQuery.paddingOf(context).bottom;

class HeaderAddButton extends StatelessWidget {
  const HeaderAddButton({super.key, required this.label, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  static const _roomForLabel = 400.0;

  @override
  Widget build(BuildContext context) => context.shape.phone
      ? IconButton(tooltip: label, onPressed: onPressed, icon: const Icon(Icons.add_rounded, size: 28))
      : MediaQuery.sizeOf(context).width < _roomForLabel
      ? IconButton.filled(
          tooltip: label,
          style: IconButton.styleFrom(
            backgroundColor: context.colors.brand,
            foregroundColor: context.colors.brandContrast,
          ),
          onPressed: onPressed,
          icon: const Icon(Icons.add_rounded),
        )
      : FilledButton.icon(onPressed: onPressed, icon: const Icon(Icons.add, size: 18), label: Text(label));
}

class EmptyPage extends StatelessWidget {
  const EmptyPage({super.key, required this.text, this.action});

  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(color: context.colors.muted, height: 1.5),
            ),
            if (action != null) ...[const SizedBox(height: 18), action!],
          ],
        ),
      ),
    ),
  );
}
