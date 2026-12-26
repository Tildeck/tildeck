import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';

class AsksBeforeClosing extends StatelessWidget {
  const AsksBeforeClosing({super.key, required this.typedIn, required this.hasTyped, required this.child});

  final List<TextEditingController> typedIn;
  final bool Function() hasTyped;
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge(typedIn),
    child: child,
    builder: (context, child) => PopScope(
      canPop: !hasTyped(),
      onPopInvokedWithResult: (popped, _) async {
        final dialog = ModalRoute.of(context);
        final navigator = Navigator.of(context);
        if (popped || !await _discards(context)) return;
        if (dialog?.isCurrent ?? false) navigator.pop();
      },
      child: child!,
    ),
  );

  static Future<bool> _discards(BuildContext context) async {
    final t = AppLocalizations.of(context);
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t.unsavedTitle),
        content: Text(t.unsavedNewBody),
        actions: [
          TextButton(
            key: const ValueKey('discardDraft'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(t.discard),
          ),
          TextButton(
            key: const ValueKey('keepEditing'),
            onPressed: () => Navigator.pop(context, false),
            child: Text(t.keepEditing),
          ),
        ],
      ),
    );
    return discard ?? false;
  }
}

void closeRouteOf<T>(BuildContext context, [T? answer]) {
  final route = ModalRoute.of(context);
  if (route == null || !route.isActive) return;
  route.isCurrent ? Navigator.pop(context, answer) : Navigator.of(context).removeRoute(route, answer);
}
