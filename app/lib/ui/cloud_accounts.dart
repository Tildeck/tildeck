import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'cloud_link_page.dart';
import 'form_section.dart';
import 'item_card.dart';
import 'page_or_dialog.dart';
import 'vault_switcher.dart';

Future<void> showCloudAccounts(BuildContext context, Vault vault) =>
    showPageOrDialog(context, ({required asDialog}) => _CloudAccountsPage(vault: vault, asDialog: asDialog));

class _CloudAccountsPage extends StatelessWidget {
  const _CloudAccountsPage({required this.vault, required this.asDialog});

  final Vault vault;
  final bool asDialog;

  void _open(BuildContext context, Vault vault, CloudProvider provider, {CloudLinkEntry? link}) {
    final navigator = Navigator.of(context)..pop();
    showCloudLink(navigator.context, vault, provider: provider, link: link);
  }

  @override
  Widget build(BuildContext context) =>
      ListenableBuilder(listenable: vault.personal, builder: (context, _) => _page(context));

  Widget _page(BuildContext context) {
    final t = AppLocalizations.of(context);
    final changeable = [...vault.personal.allVaults.where((vault) => vault.takesChanges)];
    final links = [
      for (final place in changeable)
        for (final link in place.cloudLinks) (place: place, link: link),
    ];
    const arrow = Padding(padding: EdgeInsets.all(8), child: Icon(Icons.chevron_right_rounded, size: 20));
    return Scaffold(
      appBar: pageOrDialogBar(context, t.cloudTitle, asDialog: asDialog),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        children: [
          Text(t.cloudIntro, style: TextStyle(color: context.colors.muted, height: 1.5)),
          const SizedBox(height: 18),
          if (links.isNotEmpty) ...[
            FormSectionTitle(t.cloudLinkedAccounts, first: true),
            ItemGrid(
              children: [
                for (final (:place, :link) in links)
                  ItemCard(
                    tapKey: ValueKey('cloudLink-${link.id}'),
                    icon: Icons.cloud_done_outlined,
                    title: place.entry<GroupEntry>(link.groupId)?.name ?? t.noGroup,
                    subtitle: withVaultBadge(place, Text(link.provider.title)),
                    trailing: arrow,
                    onTap: () => _open(context, place, link.provider, link: link),
                  ),
              ],
            ),
          ],
          FormSectionTitle(t.cloudNewLink, first: links.isEmpty),
          ItemGrid(
            minWidth: 240,
            children: [
              for (final provider in CloudProvider.values)
                ItemCard(
                  tapKey: ValueKey('cloudProvider-${provider.name}'),
                  icon: Icons.cloud_outlined,
                  title: provider.title,
                  subtitle: Text(switch (provider) {
                    CloudProvider.aws => 'EC2, Lightsail',
                    CloudProvider.digitalOcean => 'Droplets',
                    CloudProvider.azure => 'Virtual machines',
                    CloudProvider.hetzner => 'Servers',
                  }),
                  trailing: arrow,
                  onTap: changeable.contains(vault) ? () => _open(context, vault, provider) : null,
                ),
            ],
          ),
        ],
      ),
    );
  }
}
