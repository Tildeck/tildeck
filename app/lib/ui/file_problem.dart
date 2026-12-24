import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/file_browser.dart';
import '../theme.dart';
import 'file_texts.dart';

Future<void> _again(FolderBrowser browser) =>
    browser is FileBrowser && !browser.store.connected ? browser.reconnect() : browser.refresh();

String? _textOf(AppLocalizations t, FolderBrowser browser) => switch (browser) {
  FileBrowser(:final store) when store.reconnection.waiting != null => reconnectionText(t, store.reconnection),
  FileBrowser(dropped: true) => browserProblemText(t, browser) ?? t.fileErrorDisconnected,
  _ => browserProblemText(t, browser),
};

class BrowserProblemBar extends StatelessWidget {
  const BrowserProblemBar({super.key, required this.browser});

  final FolderBrowser browser;

  static const _buttonsBesideText = 560.0;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final browser = this.browser;
    final dropped = browser is FileBrowser && browser.dropped;
    final text = _textOf(t, browser);
    if (text == null || (dropped && browser.loading)) return const SizedBox.shrink();
    final waiting = browser is FileBrowser && browser.store.reconnection.waiting != null;
    final offers = dropped || browser.connectProblem != null || browser.problem == FileProblem.disconnected;
    final message = Text(
      text,
      key: const ValueKey('filesProblem'),
      style: TextStyle(color: c.danger),
    );
    final buttons = [
      if (browser is FileBrowser && waiting)
        TextButton(
          key: const ValueKey('filesCancelReconnect'),
          onPressed: browser.store.cancelReconnect,
          child: Text(t.cancel),
        ),
      if (offers)
        TextButton.icon(
          key: const ValueKey('filesReconnect'),
          onPressed: () => _again(browser),
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: Text(waiting ? t.reconnectNow : t.reconnect),
        ),
    ];
    return Container(
      width: double.infinity,
      color: c.danger.withValues(alpha: 0.1),
      padding: EdgeInsetsDirectional.fromSTEB(16, offers ? 4 : 10, 8, offers ? 4 : 10),
      child: LayoutBuilder(
        builder: (context, box) => waiting && box.maxWidth < _buttonsBesideText
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(padding: const EdgeInsetsDirectional.only(top: 6, end: 8), child: message),
                  OverflowBar(
                    alignment: MainAxisAlignment.end,
                    overflowAlignment: OverflowBarAlignment.end,
                    children: buttons,
                  ),
                ],
              )
            : Row(
                children: [
                  Expanded(child: message),
                  ...buttons,
                ],
              ),
      ),
    );
  }
}

class BrowserNotOpen extends StatelessWidget {
  const BrowserNotOpen({super.key, required this.browser});

  final FolderBrowser browser;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final problem = _textOf(t, browser);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: problem == null || browser.loading
            ? Text(t.filesOpening, style: TextStyle(color: c.muted))
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.cloud_off_rounded, size: 40, color: c.muted),
                  const SizedBox(height: 12),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 380),
                    child: Text(problem, key: const ValueKey('filesProblem'), textAlign: TextAlign.center),
                  ),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    key: const ValueKey('filesRetry'),
                    onPressed: () => _again(browser),
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: Text(t.tryAgain),
                  ),
                ],
              ),
      ),
    );
  }
}
