import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/teams/team_event.dart';
import 'package:tildeck/vault/models.dart';

import 'hosts_support.dart';
import 'teams_support.dart';
import 'waits.dart';

extension SharedVaultTester on WidgetTester {
  Future<T> outside<T>(Future<T> Function() work) async => (await runAsync(work)) as T;

  Future<TeamWorld> teamWorld() async {
    final world = await outside(TeamWorld.create);
    addTearDown(() => runAsync(world.close));
    return world;
  }

  Future<void> closeWorldOf(TeamDevice device) async {
    await pumpWidget(const SizedBox());
    await untilDone(device.world.close, 'the devices to close');
  }

  Future<TeamDevice> personIn(TeamWorld world, String id, String name) async {
    final device = await outside(() => world.person(id, name));
    savedWith(device.vault);
    return device;
  }

  Future<TeamDevice> withSharedVault(
    List<VaultEntry> entries, {
    TeamRole role = TeamRole.manager,
    List<VaultEntry> personal = const [],
  }) async {
    final world = await teamWorld();
    final dana = await personIn(world, danaId, 'dana');
    await runAsync(() async {
      await dana.createTeam();
      await dana.shared.putAll(entries);
      await dana.sync();
    });
    if (role == TeamRole.manager) {
      await runAsync(() => dana.vault.putAll(personal));
      return dana;
    }
    final noam = await personIn(world, noamId, 'noam');
    await runAsync(() async {
      await dana.add(noam, role);
      await noam.vault.putAll(personal);
    });
    return noam;
  }
}

extension Shared on TeamDevice {
  String refTo(VaultEntry entry) => shared.refTo(entry.id);
}
