import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';

typedef OpenLink = Future<bool> Function(Uri link);

bool _opensOutside(Uri link) => switch (link.scheme) {
  'http' || 'https' => link.host.isNotEmpty,
  'mailto' => true,
  _ => false,
};

Future<bool> openLinkOutside(Uri link) async {
  if (!_opensOutside(link)) return false;
  try {
    return await launchUrl(link, mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}

Future<void> showLink(BuildContext context, Uri link, {String? shownAs, OpenLink open = openLinkOutside}) async {
  final t = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final looksLikeAnother = shownAs != null || link.scheme != 'mailto' && link.userInfo.isNotEmpty;
  if (_opensOutside(link) && looksLikeAnother) {
    final agreed = await showDialog<bool>(
      context: context,
      builder: (_) => _AddressDialog(address: '$link', shownAs: shownAs),
    );
    if (agreed != true) return;
  }
  if (_opensOutside(link) && await open(link)) return;
  messenger.showSnackBar(
    SnackBar(content: Text(t.linkNotOpened('$link'), maxLines: 5, overflow: TextOverflow.ellipsis)),
  );
}

class _AddressDialog extends StatelessWidget {
  const _AddressDialog({required this.address, this.shownAs});

  final String address;
  final String? shownAs;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return AlertDialog(
      title: Text(t.openLinkTitle),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: c.well,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: c.line),
                ),
                child: Text(
                  address,
                  key: const ValueKey('linkAddress'),
                  textDirection: TextDirection.ltr,
                  style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13),
                ),
              ),
              if (shownAs case final text?) ...[
                const SizedBox(height: 10),
                Text(
                  t.openLinkShownAs(text.trim()),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: c.muted),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t.cancel)),
        FilledButton(
          key: const ValueKey('confirmOpenLink'),
          onPressed: () => Navigator.pop(context, true),
          child: Text(t.open),
        ),
      ],
    );
  }
}
