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

void registerBundledLicences() {
  LicenseRegistry.addLicense(() async* {
    for (final (name, path) in [
      ('Heebo', 'assets/fonts/OFL.txt'),
      ('JetBrains Mono', 'assets/fonts/jetbrains-mono/OFL.txt'),
      ('Fira Code', 'assets/fonts/fira-code/OFL.txt'),
      ('Source Code Pro', 'assets/fonts/source-code-pro/OFL.txt'),
      ('Ubuntu Mono', 'assets/fonts/ubuntu-mono/UFL.txt'),
      ('DejaVu Sans Mono', 'assets/fonts/dejavu-sans-mono/LICENSE.txt'),
      ('Symbols Nerd Font', 'assets/fonts/nerd-symbols/LICENSE.txt'),
    ]) {
      yield LicenseEntryWithLineBreaks([name], await rootBundle.loadString(path));
    }
  });
}

class AboutSettings extends StatelessWidget {
  const AboutSettings({super.key, required this.draft, this.openLink = openLinkOutside});

  final SettingsDraft draft;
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
        if (updates != null) ...[_Updates(updates: updates, openLink: openLink), const SizedBox(height: 6)],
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
  const _Updates({required this.updates, required this.openLink});

  final UpdateChecker updates;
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
            if (updates.state == UpdateState.available)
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
