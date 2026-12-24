import 'package:flutter/material.dart';

import '../files/folder_browser.dart';
import '../l10n/app_localizations.dart';
import '../theme.dart';

class DeletionBar extends StatelessWidget {
  const DeletionBar({super.key, required this.browser});

  final FolderBrowser browser;

  @override
  Widget build(BuildContext context) {
    final deletion = browser.deleting;
    if (deletion == null) return const SizedBox.shrink();
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return Container(
      color: c.tint.withValues(alpha: 0.6),
      padding: const EdgeInsetsDirectional.fromSTEB(16, 2, 8, 2),
      child: Row(
        children: [
          Icon(Icons.delete_outline_rounded, size: 18, color: c.brand),
          const SizedBox(width: 10),
          Expanded(child: Text(t.deletedOf(deletion.done, deletion.found), key: const ValueKey('deletionProgress'))),
          TextButton(key: const ValueKey('stopDeleting'), onPressed: deletion.stop, child: Text(t.stopDeleting)),
        ],
      ),
    );
  }
}
