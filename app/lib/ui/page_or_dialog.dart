import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import 'desktop_sidebar.dart' show isDesktopLayout;

Future<void> showPageOrDialog(BuildContext context, Widget Function({required bool asDialog}) page) {
  if (!isDesktopLayout(context)) {
    return Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page(asDialog: false)));
  }
  return showDialog<void>(
    context: context,
    builder: (dialog) => Dialog(
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: 620,
        height: (MediaQuery.sizeOf(dialog).height * 0.85).clamp(320, 760),
        child: page(asDialog: true),
      ),
    ),
  );
}

AppBar pageOrDialogBar(BuildContext context, String title, {required bool asDialog}) => AppBar(
  title: Text(title),
  automaticallyImplyLeading: !asDialog,
  actions: [
    if (asDialog)
      IconButton(
        tooltip: AppLocalizations.of(context).close,
        icon: const Icon(Icons.close_rounded),
        onPressed: () => Navigator.maybePop(context),
      ),
  ],
);
