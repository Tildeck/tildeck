import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/app_localizations.dart';

typedef OpenLink = Future<bool> Function(Uri link);

/// Opens a web page in the system's browser. False when it did not open.
Future<bool> openLinkOutside(Uri link) async {
  if (link.scheme != 'https' && link.scheme != 'http') return false;
  try {
    return await launchUrl(link, mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}

/// Opens [link], and shows its address when it did not open.
Future<void> showLink(BuildContext context, Uri link, {OpenLink open = openLinkOutside}) async {
  final t = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  if (!await open(link)) messenger.showSnackBar(SnackBar(content: Text(t.linkNotOpened('$link'))));
}
