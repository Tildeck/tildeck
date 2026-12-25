import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:xterm/xterm.dart';

import '../l10n/app_localizations.dart';

class TerminalForReaders extends StatefulWidget {
  const TerminalForReaders({
    super.key,
    required this.view,
    required this.terminal,
    required this.scroll,
    required this.child,
  });

  final GlobalKey<TerminalViewState> view;
  final Terminal terminal;
  final ScrollController scroll;
  final Widget child;

  @override
  State<TerminalForReaders> createState() => _TerminalForReadersState();
}

class _TerminalForReadersState extends State<TerminalForReaders> {
  static const _atMostEvery = Duration(milliseconds: 500);
  static final _pictures = RegExp(r'\p{Co}', unicode: true);

  late bool _isRead = SemanticsBinding.instance.semanticsEnabled;
  String _text = '';
  Timer? _pause;
  bool _changedMeanwhile = false;

  @override
  void initState() {
    super.initState();
    SemanticsBinding.instance.addSemanticsEnabledListener(_readersChanged);
    if (_isRead) _follow(widget);
  }

  @override
  void didUpdateWidget(TerminalForReaders old) {
    super.didUpdateWidget(old);
    if (!_isRead || (old.terminal == widget.terminal && old.scroll == widget.scroll)) return;
    _unfollow(old);
    _follow(widget);
  }

  void _follow(TerminalForReaders widget) {
    widget.terminal.addListener(_changed);
    widget.scroll.addListener(_changed);
    _changed();
  }

  void _unfollow(TerminalForReaders widget) {
    widget.terminal.removeListener(_changed);
    widget.scroll.removeListener(_changed);
    _pause?.cancel();
    _pause = null;
  }

  void _readersChanged() {
    final isRead = SemanticsBinding.instance.semanticsEnabled;
    if (!mounted || isRead == _isRead) return;
    _isRead = isRead;
    _isRead ? _follow(widget) : _unfollow(widget);
    setState(() {});
  }

  void _changed() {
    if (_pause != null) {
      _changedMeanwhile = true;
      return;
    }
    _changedMeanwhile = false;
    _pause = Timer(_atMostEvery, () {
      _pause = null;
      if (_changedMeanwhile) _changed();
    });
    WidgetsBinding.instance
      ..addPostFrameCallback((_) => _read())
      ..scheduleFrame();
  }

  void _read() {
    if (!mounted || !_isRead) return;
    final text = _visibleText();
    if (text != _text) setState(() => _text = text);
  }

  String _visibleText() {
    final render = widget.view.currentState?.renderTerminal;
    if (render == null || !widget.scroll.hasClients) return '';
    final terminal = widget.terminal, buffer = terminal.buffer;
    final first = (widget.scroll.offset / render.lineHeight).round();
    final last = min(first + terminal.viewHeight, buffer.height) - 1;
    if (last < first) return '';
    final lines = buffer.getText(BufferRangeLine(CellOffset(0, first), CellOffset(terminal.viewWidth, last)));
    return lines.replaceAll(_pictures, '').split('\n').map((line) => line.trimRight()).join('\n').trim();
  }

  @override
  void dispose() {
    SemanticsBinding.instance.removeSemanticsEnabledListener(_readersChanged);
    if (_isRead) _unfollow(widget);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    container: _isRead,
    label: _isRead ? AppLocalizations.of(context).terminalForReaders : null,
    value: _isRead ? _text : null,
    child: widget.child,
  );
}
