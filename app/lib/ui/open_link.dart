import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';

const _openedSchemes = {'http', 'https', 'mailto'};

@visibleForTesting
Future<bool> Function(Uri address) launchAddress = (address) =>
    launchUrl(address, mode: LaunchMode.externalApplication);

Uri? openableAddress(String address) {
  final uri = Uri.tryParse(address.trim());
  if (uri == null || !_openedSchemes.contains(uri.scheme)) return null;
  return uri.scheme != 'mailto' && uri.host.isEmpty ? null : uri;
}

Future<void> openLink(BuildContext context, String address, {String? shownAs}) async {
  final t = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  void failed() => messenger.showSnackBar(SnackBar(content: Text(t.linkNotOpened)));
  final uri = openableAddress(address);
  if (uri == null) return failed();
  if (shownAs != null || uri.userInfo.isNotEmpty && uri.scheme != 'mailto') {
    final agreed = await showDialog<bool>(
      context: context,
      builder: (_) => _AddressDialog(address: address.trim(), shownAs: shownAs),
    );
    if (agreed != true) return;
  }
  try {
    if (!await launchAddress(uri)) failed();
  } catch (_) {
    failed();
  }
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
                  color: c.page,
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
