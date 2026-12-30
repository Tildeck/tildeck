import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';
import '../logo.dart';
import '../platform/open_link.dart';
import '../theme.dart';
import '../updates.dart';
import 'choice_card.dart';
import 'settings_page.dart' show SettingsDraft;
import 'update_dialog.dart';

void registerBundledLicences() {
  LicenseRegistry.addLicense(() async* {
    for (final (name, path) in [
      ('Heebo', 'assets/fonts/OFL.txt'),
      ('JetBrains Mono', 'assets/fonts/jetbrains-mono/OFL.txt'),
      ('Fira Code', 'assets/fonts/fira-code/OFL.txt'),
      ('Source Code Pro', 'assets/fonts/source-code-pro/OFL.txt'),
      ('Ubuntu Mono', 'assets/fonts/ubuntu-mono/UFL.txt'),
      ('DejaVu Sans Mono', 'assets/fonts/dejavu-sans-mono/LICENSE.txt'),
      ('Meslo LG S', 'assets/fonts/meslo-lg-s/LICENSE.txt'),
      ('Cascadia Code', 'assets/fonts/cascadia-code/OFL.txt'),
      ('Symbols Nerd Font', 'assets/fonts/nerd-symbols/LICENSE.txt'),
      ('Fig autocomplete', 'assets/commands/LICENSE.txt'),
      ('YubiKit', 'assets/licences/apache-2.0.txt'),
      ('JSpecify', 'assets/licences/apache-2.0.txt'),
      ('SLF4J', 'assets/licences/slf4j.txt'),
      ('go-mssqldb', 'assets/licences/go-mssqldb.txt'),
      ('mssql-always-encrypted', 'assets/licences/mssql-always-encrypted.txt'),
      ('sqlexp', 'assets/licences/sqlexp.txt'),
      ('civil', 'assets/licences/apache-2.0.txt'),
      ('google/uuid', 'assets/licences/uuid.txt'),
      ('decimal', 'assets/licences/decimal.txt'),
      ('Go', 'assets/licences/go.txt'),
      ('System logos', 'assets/licences/system-logos.txt'),
    ]) {
      yield LicenseEntryWithLineBreaks([name], await rootBundle.loadString(path));
    }
  });
}

class AboutSettings extends StatelessWidget {
  const AboutSettings({super.key, required this.draft, this.closing, this.openLink = openLinkOutside});

  final SettingsDraft draft;
  final AppClosing? closing;
  final OpenLink openLink;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final updates = UpdateScope.of(context);
    final version = updates == null || updates.version == developmentVersion
        ? t.aboutDevBuild
        : t.aboutVersion(updates.version);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 12),
        Row(
          children: [
            TildeckLogo(tile: c.brand, stroke: c.brandContrast, size: 56),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(t.appName, style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w800, height: 1.2)),
                  Text(version, key: const ValueKey('aboutVersion'), style: text.titleMedium),
                  Text(t.aboutTagline, style: TextStyle(color: c.muted)),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 28),
        if (updates != null) ...[
          _Updates(updates: updates, closing: closing, openLink: openLink),
          const SizedBox(height: 6),
        ],
        SwitchListTile(
          key: const ValueKey('checkUpdates'),
          contentPadding: EdgeInsets.zero,
          value: draft.device.checkUpdates ?? updates?.isRelease ?? false,
          onChanged: (v) => draft.setDevice(draft.device.copyWith(checkUpdates: v)),
          title: Text(t.updatesAuto, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(t.updatesAutoHelp, style: TextStyle(color: c.muted, fontSize: 13)),
        ),
        const SizedBox(height: 22),
        ChoiceCard(
          key: const ValueKey('openProject'),
          icon: Icons.public_rounded,
          title: t.aboutProject,
          help: t.aboutProjectHelp,
          onTap: () => showLink(context, projectPage, open: openLink),
        ),
        ChoiceCard(
          key: const ValueKey('openLicences'),
          icon: Icons.description_outlined,
          title: t.aboutLicences,
          help: t.aboutLicencesHelp,
          onTap: () => showLicensePage(
            context: context,
            applicationName: t.appName,
            applicationVersion: version,
            applicationIcon: Padding(
              padding: const EdgeInsets.all(12),
              child: TildeckLogo(tile: c.brand, stroke: c.brandContrast, size: 48),
            ),
          ),
        ),
      ],
    );
  }
}

class _Updates extends StatelessWidget {
  const _Updates({required this.updates, required this.closing, required this.openLink});

  final UpdateChecker updates;
  final AppClosing? closing;
  final OpenLink openLink;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final (String? said, Color color) = switch (updates.state) {
      UpdateState.idle || UpdateState.checking => (null, c.muted),
      UpdateState.current => (t.updatesCurrent, c.success),
      UpdateState.available => (t.updatesAvailable(updates.available!), c.brand),
      UpdateState.failed => (t.updatesFailed, c.danger),
    };
    final checking = updates.state == UpdateState.checking;
    final setup = updates.setup, closing = this.closing;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (said != null) ...[
          Text(
            said,
            key: const ValueKey('updateState'),
            style: TextStyle(color: color, fontWeight: FontWeight.w700, height: 1.4),
          ),
          const SizedBox(height: 12),
        ],
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            if (setup != null && closing != null)
              FilledButton(
                key: const ValueKey('updateNow'),
                onPressed: () => showUpdateDialog(
                  context,
                  installer: updates.installer!,
                  setup: setup,
                  closing: closing,
                  openLink: openLink,
                ),
                child: Text(t.updateNow),
              )
            else if (updates.state == UpdateState.available)
              FilledButton(
                key: const ValueKey('openReleases'),
                onPressed: () => showLink(context, releasesPage, open: openLink),
                child: Text(t.openReleases),
              ),
            OutlinedButton(
              key: const ValueKey('checkForUpdates'),
              onPressed: checking ? null : updates.check,
              child: Text(checking ? t.working : t.updatesCheck),
            ),
          ],
        ),
      ],
    );
  }
}
