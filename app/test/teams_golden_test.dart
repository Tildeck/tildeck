import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/teams/team_event.dart';
import 'package:tildeck/teams/teams.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/cloud_link_page.dart';
import 'package:tildeck/ui/copy_to_vault.dart';
import 'package:tildeck/ui/hosts_page.dart';
import 'package:tildeck/ui/move_to_vault.dart';
import 'package:tildeck/ui/phone_look.dart';
import 'package:tildeck/ui/team_notices.dart';
import 'package:tildeck/ui/team_page.dart';
import 'package:tildeck/ui/team_vault_page.dart';
import 'package:tildeck/vault/models.dart';

import 'golden_test.dart' show loadFonts;
import 'hosts_support.dart';
import 'shared_vault_ui_support.dart';
import 'teams_support.dart';
import 'test_secrets.dart';

const _looks = [
  (locale: 'en', brightness: Brightness.light, size: desktopWindow, name: 'desktop_en_light'),
  (locale: 'he', brightness: Brightness.dark, size: desktopWindow, name: 'desktop_he_dark'),
  (locale: 'he', brightness: Brightness.light, size: Size(400, 860), name: 'phone_he_light'),
  (locale: 'en', brightness: Brightness.dark, size: Size(400, 860), name: 'phone_en_dark'),
];

HostEntry _host(String id, String name, {String group = '', List<String> tags = const []}) => HostEntry(
  id: id,
  name: name,
  group: group,
  tags: tags,
  host: '$id.example.com',
  username: 'deploy',
  password: testSecret(),
);

void main() {
  setUpAll(loadFonts);

  for (final look in _looks) {
    Future<void> show(WidgetTester tester, Widget page) async {
      tester.window(look.size);
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildTheme(look.brightness),
          locale: Locale(look.locale),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          builder: (_, child) => PhoneLook(child: child!),
          home: page,
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<BuildContext> showAnyPage(WidgetTester tester) async {
      await show(tester, const Scaffold(body: SizedBox()));
      return tester.element(find.byType(Scaffold));
    }

    Future<void> looksLike(String page) =>
        expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/teams_${page}_${look.name}.png'));

    testWidgets('hosts of two vaults ${look.name}', (tester) async {
      final noam = await tester.withSharedVault(
        [
          _host('web', 'Web', tags: ['linux']),
          _host('db', 'Database', group: 'Data'),
        ],
        role: TeamRole.editor,
        personal: [_host('nas', 'NAS'), _host('lab', 'Lab')],
      );
      await show(
        tester,
        Scaffold(
          body: HostsPage(vault: noam.vault, desktop: look.size == desktopWindow, onConnect: (_) {}),
        ),
      );
      await looksLike('hosts');
    });

    testWidgets('a team ${look.name}', (tester) async {
      final world = await tester.teamWorld();
      final dana = await tester.personIn(world, danaId, 'dana'), noam = await tester.personIn(world, noamId, 'noam');
      await tester.runAsync(() async {
        await dana.createTeam();
        await dana.add(noam, TeamRole.reader);
      });
      await show(tester, TeamPage(teams: dana.teams, teamId: dana.team.id));
      await looksLike('team');
      await show(tester, TeamVaultPage(teams: dana.teams, teamId: dana.team.id, vaultId: dana.shared.vaultId));
      await looksLike('vault');
    });

    testWidgets('a team that needs attention ${look.name}', (tester) async {
      final world = await tester.teamWorld();
      final dana = await tester.personIn(world, danaId, 'dana'), noam = await tester.personIn(world, noamId, 'noam');
      await tester.runAsync(() async {
        await dana.createTeam();
        await dana.shared.put(_host('web', 'Web'));
        await dana.add(noam, TeamRole.editor);
        final backup = world.server.backup();
        await dana.teams.removeMember(dana.team.id, noamId);
        world.server.restore(backup);
        await dana.sync();
        final team = dana.team.id;
        await dana.teams.goOnAfterRestore(team, (await dana.teams.readRestoredTeam(team))!);
        await dana.shared.put(_host('new', 'New'));
        await dana.sync();
      });
      await show(tester, TeamPage(teams: dana.teams, teamId: dana.team.id));
      await looksLike('notice');
      await show(
        tester,
        Scaffold(
          body: HostsPage(
            vault: dana.vault,
            desktop: look.size == desktopWindow,
            onConnect: (_) {},
            notice: TeamAttentionLine(teams: dana.teams, onOpen: (_) {}),
          ),
        ),
      );
      await looksLike('attention');
    });

    testWidgets('a cloud account of a shared vault ${look.name}', (tester) async {
      const group = GroupEntry(id: 'group', name: 'Cloud');
      final link = CloudLinkEntry(
        id: 'link',
        provider: CloudProvider.hetzner,
        groupId: group.id,
        hostIdSeed: testSecret(),
        credentials: {'token': testSecret()},
      );
      final world = await tester.teamWorld();
      final dana = await tester.personIn(world, danaId, 'dana'), noam = await tester.personIn(world, noamId, 'noam');
      await tester.runAsync(() async {
        await dana.createTeam();
        await dana.shared.putAll([group, link, _host('web', 'Web', group: group.name)]);
        await dana.sync();
        await dana.add(noam, TeamRole.reader);
      });
      await show(tester, CloudLinkPage(vault: dana.shared, provider: CloudProvider.hetzner, onVault: (_) {}));
      await looksLike('cloud_link');
      await show(
        tester,
        Scaffold(
          body: HostsPage(vault: noam.vault, desktop: look.size == desktopWindow, onConnect: (_) {}),
        ),
      );
      await looksLike('cloud_reader');
      await show(tester, TeamPage(teams: dana.teams, teamId: dana.team.id));
      await tester.ensureVisible(byKey('person-$noamId'));
      await tester.pumpAndSettle();
      await tester.tapKey('person-$noamId');
      await tester.ensureVisible(byKey('removePerson'));
      await tester.pumpAndSettle();
      await tester.tapKey('removePerson');
      await tester.openPart('cloudsToChange');
      await looksLike('cloud_removal');
    });

    testWidgets('copying a host to a shared vault ${look.name}', (tester) async {
      final key = KeyEntry(id: 'key', name: 'Deploy', privateKey: testSecret(), publicKey: 'ssh-ed25519 AAAA deploy');
      final jump = _host('gate', 'Gate');
      final web = HostEntry(
        id: 'web',
        name: 'Web',
        host: 'web.example.com',
        username: 'deploy',
        auth: HostAuth.key,
        keyId: key.id,
        jumpHostId: jump.id,
      );
      final dana = await tester.withSharedVault([_host('db', 'Database')], personal: [key, jump, web]);
      final context = await showAnyPage(tester);
      copyToVaultWithDialog(context, dana.vault, [web]).ignore();
      await tester.pumpAndSettle();
      await looksLike('copy');
    });

    testWidgets('moving a group to another vault ${look.name}', (tester) async {
      final key = KeyEntry(id: 'key', name: 'deploy key', privateKey: testSecret());
      HostEntry withKey(String id, String name, {String group = ''}) =>
          _host(id, name, group: group).copyWith(auth: HostAuth.key, keyId: () => 'key');
      final dana = await tester.withSharedVault(
        [_host('mail', 'Mail', group: 'Servers')],
        personal: [
          key,
          GroupEntry(id: 'servers', name: 'Servers', username: 'deploy', password: testSecret()),
          withKey('web', 'Web', group: 'Servers'),
          _host('db', 'Database', group: 'Servers/Data'),
          withKey('nas', 'NAS'),
          _host('lab', 'Lab').copyWith(jumpHostIds: ['web']),
        ],
      );
      final context = await showAnyPage(tester);
      moveGroupToVaultWithDialog(context, dana.vault, 'Servers').ignore();
      await tester.pumpAndSettle();
      await tester.tapKey('copySecret-password-db');
      await looksLike('move');
    });

    testWidgets('moving a group of a cloud account to another vault ${look.name}', (tester) async {
      HostEntry made(String id, String name, String group) => _host(id, name, group: group).copyWith(
        cloud: () => CloudOrigin(
          linkId: 'link',
          provider: CloudProvider.hetzner,
          machine: id,
          name: name,
          address: '$id.example.com',
        ),
      );
      final dana = await tester.withSharedVault(
        const [],
        personal: [
          const GroupEntry(id: 'cloud', name: 'Cloud'),
          const CloudLinkEntry(id: 'link', provider: CloudProvider.hetzner, groupId: 'cloud', hostIdSeed: 'link'),
          made('web', 'Web', 'Cloud'),
          made('db', 'Database', 'Cloud'),
          made('nas', 'NAS', ''),
        ],
      );
      final context = await showAnyPage(tester);
      moveGroupToVaultWithDialog(context, dana.vault, 'Cloud').ignore();
      await tester.pumpAndSettle();
      await looksLike('move_cloud');
    });
  }
}
