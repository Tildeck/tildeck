import 'dart:math' show max;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../l10n/app_localizations.dart';
import '../platform/title_bar.dart';
import '../theme.dart';
import 'tab_strip.dart' show tabBarHeight;

class WindowFrame extends StatefulWidget {
  const WindowFrame({super.key, required this.child});

  final Widget child;

  static const titleBarHeight = tabBarHeight;
  static const _buttonWidth = 46.0;
  static const _buttonCount = 3;

  static bool isAround(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_InWindowFrame>() != null;

  static double buttonsWidth(BuildContext context) => isAround(context) ? _buttonWidth * _buttonCount : 0;

  @override
  State<WindowFrame> createState() => _WindowFrameState();
}

class _InWindowFrame extends InheritedWidget {
  const _InWindowFrame({required super.child});

  @override
  bool updateShouldNotify(_InWindowFrame old) => false;
}

class _WindowFrameState extends State<WindowFrame> {
  final _content = GlobalKey();
  final _maximizeButton = GlobalKey();
  bool _maximized = false;
  MaximizeButtonState _maximizeState = MaximizeButtonState.idle;

  @override
  void initState() {
    super.initState();
    WindowControls.listen(
      onMaximized: (maximized) => setState(() => _maximized = maximized),
      onMaximizeButton: (state) => setState(() => _maximizeState = state),
    );
  }

  @override
  void dispose() {
    WindowControls.stopListening();
    super.dispose();
  }

  void _placeMaximizeButton(double pixelRatio) {
    if (!mounted) return;
    final button = _maximizeButton.currentContext!.findRenderObject()! as RenderBox;
    final place = button.localToGlobal(Offset.zero) & button.size;
    WindowControls.placeMaximizeButton(
      Rect.fromLTRB(
        place.left * pixelRatio,
        place.top * pixelRatio,
        place.right * pixelRatio,
        place.bottom * pixelRatio,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final media = MediaQuery.of(context);
    Directionality.of(context);
    WidgetsBinding.instance.addPostFrameCallback((_) => _placeMaximizeButton(media.devicePixelRatio));
    EdgeInsets below(EdgeInsets padding) => padding.copyWith(top: max(padding.top, WindowFrame.titleBarHeight));
    return Stack(
      children: [
        Positioned.fill(
          child: MediaQuery(
            key: _content,
            data: media.copyWith(padding: below(media.padding), viewPadding: below(media.viewPadding)),
            child: _InWindowFrame(child: widget.child),
          ),
        ),
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: WindowFrame.titleBarHeight,
          child: _AroundTitleBarControls(
            content: _content,
            child: GestureDetector(
              key: const ValueKey('titleBar'),
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onPanStart: (_) => WindowControls.startDrag(),
              onDoubleTap: WindowControls.toggleMaximized,
              onSecondaryTapUp: (_) => WindowControls.showSystemMenu(),
            ),
          ),
        ),
        PositionedDirectional(
          top: 0,
          end: 0,
          height: WindowFrame.titleBarHeight,
          child: Row(
            children: [
              _WindowButton(
                key: const ValueKey('minimizeWindow'),
                glyph: _Glyph.minimize,
                label: t.minimizeWindow,
                onPressed: WindowControls.minimize,
              ),
              KeyedSubtree(
                key: _maximizeButton,
                child: _WindowButton(
                  key: const ValueKey('maximizeWindow'),
                  glyph: _maximized ? _Glyph.restore : _Glyph.maximize,
                  label: _maximized ? t.restoreWindow : t.maximizeWindow,
                  state: _maximizeState,
                  onPressed: WindowControls.toggleMaximized,
                ),
              ),
              _WindowButton(
                key: const ValueKey('closeWindow'),
                glyph: _Glyph.close,
                label: t.closeWindow,
                onPressed: WindowControls.close,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class TitleBarControl extends SingleChildRenderObjectWidget {
  const TitleBarControl({super.key, required Widget super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderTitleBarControl();
}

class _RenderTitleBarControl extends RenderProxyBoxWithHitTestBehavior {
  _RenderTitleBarControl() : super(behavior: HitTestBehavior.opaque);
}

class _AroundTitleBarControls extends SingleChildRenderObjectWidget {
  const _AroundTitleBarControls({required this.content, required Widget super.child});

  final GlobalKey content;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderAroundTitleBarControls(content);
}

class _RenderAroundTitleBarControls extends RenderProxyBox {
  _RenderAroundTitleBarControls(this._content);

  final GlobalKey _content;

  bool _onControl(Offset position) {
    final content = _content.currentContext!.findRenderObject()! as RenderBox;
    final under = BoxHitTestResult();
    content.hitTest(under, position: content.globalToLocal(localToGlobal(position)));
    return under.path.any((entry) => entry.target is _RenderTitleBarControl);
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (size.contains(position) && !_onControl(position)) super.hitTest(result, position: position);
    const hidesTheContent = false;
    return hidesTheContent;
  }
}

enum _Glyph { minimize, maximize, restore, close }

class _WindowButton extends StatefulWidget {
  const _WindowButton({
    super.key,
    required this.glyph,
    required this.label,
    required this.onPressed,
    this.state = MaximizeButtonState.idle,
  });

  final _Glyph glyph;
  final String label;
  final VoidCallback onPressed;
  final MaximizeButtonState state;

  @override
  State<_WindowButton> createState() => _WindowButtonState();
}

class _WindowButtonState extends State<_WindowButton> {
  static const _closeRed = Color(0xFFC42B1C);

  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final pressed = _pressed || widget.state == MaximizeButtonState.pressed;
    final lit = _hovered || pressed || widget.state == MaximizeButtonState.hovered;
    final closing = lit && widget.glyph == _Glyph.close;
    final under = closing
        ? _closeRed.withValues(alpha: pressed ? 0.85 : 1)
        : c.ink.withValues(alpha: pressed ? 0.16 : 0.1);
    return Semantics(
      button: true,
      label: widget.label,
      onTap: widget.onPressed,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTapDown: (_) => setState(() => _pressed = true),
          onTapCancel: () => setState(() => _pressed = false),
          onTapUp: (_) => setState(() => _pressed = false),
          onTap: widget.onPressed,
          child: Container(
            width: WindowFrame._buttonWidth,
            height: WindowFrame.titleBarHeight,
            color: lit ? under : Colors.transparent,
            alignment: Alignment.center,
            child: CustomPaint(
              size: const Size.square(10),
              painter: _GlyphPainter(
                widget.glyph,
                closing
                    ? Colors.white
                    : lit
                    ? c.ink
                    : c.muted,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _GlyphPainter extends CustomPainter {
  const _GlyphPainter(this.glyph, this.color);

  final _Glyph glyph;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1;
    final Size(:width, :height) = size;
    RRect square(Rect rect) => RRect.fromRectAndRadius(rect, const Radius.circular(1.2));
    switch (glyph) {
      case _Glyph.minimize:
        canvas.drawLine(Offset(0, height / 2), Offset(width, height / 2), line);
      case _Glyph.maximize:
        canvas.drawRRect(square(Offset.zero & size), line);
      case _Glyph.restore:
        canvas
          ..drawRRect(square(Rect.fromLTRB(0, 2.5, width - 2.5, height)), line)
          ..drawPath(
            Path()
              ..moveTo(2.5, 0)
              ..lineTo(width - 1.2, 0)
              ..quadraticBezierTo(width, 0, width, 1.2)
              ..lineTo(width, height - 2.5),
            line,
          );
      case _Glyph.close:
        canvas
          ..drawLine(Offset.zero, Offset(width, height), line)
          ..drawLine(Offset(width, 0), Offset(0, height), line);
    }
  }

  @override
  bool shouldRepaint(_GlyphPainter old) => old.glyph != glyph || old.color != color;
}
